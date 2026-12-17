package scanner

import (
	"context"
	"database/sql"
	"errors"
	"marquee/internal/db"
	"os"
	"path/filepath"
	"strings"
	"time"

	"marquee/internal/library"
	"marquee/internal/probe"
)

const batchSize = 200

type outcome int

const (
	added outcome = iota
	updated
	moved
)

// writer applies scan results to the database in batched transactions. It is used from a
// single goroutine.
type writer struct {
	db       *sql.DB
	tx       *sql.Tx
	lib      library.Library
	dirs     map[string][]string
	existing map[string]existingFile
	missing  map[string]existingFile // path → file not found on disk (yet)
	pending  int
	began    time.Time
	keyCache map[string]int64 // type|scan_key → item id
	// now is when the scan started; liveRoots are the library folders it could read.
	now       time.Time
	liveRoots []string
}

// maxHold is how long a write transaction stays open: the database has one writer, and
// playback progress, sign-ins and history wait for it.
const maxHold = 500 * time.Millisecond

func (w *writer) begin(ctx context.Context) error {
	if w.keyCache == nil {
		w.keyCache = map[string]int64{}
	}
	tx, err := w.db.BeginTx(ctx, nil)
	w.tx, w.began = tx, time.Now()
	return err
}

// ensure opens a transaction if none is open (they're opened only when there's writing to
// do, never while waiting for files to be probed).
func (w *writer) ensure(ctx context.Context) error {
	if w.tx != nil {
		return nil
	}
	return w.begin(ctx)
}

func (w *writer) rollback() {
	if w.tx != nil {
		w.tx.Rollback()
	}
}

// maybeCommit commits every batchSize files or maxHold, whichever comes first; the next
// write opens a new transaction.
func (w *writer) maybeCommit(ctx context.Context) error {
	w.pending++
	if w.pending < batchSize && time.Since(w.began) < maxHold {
		return nil
	}
	w.pending = 0
	err := w.tx.Commit()
	w.tx = nil
	return err
}

func (w *writer) restore(ctx context.Context, ids []int64) error {
	for _, id := range ids {
		if _, err := w.tx.ExecContext(ctx, `UPDATE media_files SET available = 1, missing_since = NULL WHERE id = ?`, id); err != nil {
			return err
		}
	}
	return nil
}

// upsert stores one probed file.
func (w *writer) upsert(ctx context.Context, c candidate, res *probe.Result) (outcome, error) {
	if e, ok := w.existing[c.Path]; ok {
		if err := w.updateFile(ctx, e.ID, c, res); err != nil {
			return updated, err
		}
		return updated, w.writeStreams(ctx, e.ID, c, res)
	}

	// A file that disappeared from one place and appeared elsewhere with the same name
	// and size was moved or its folder renamed: keep the record (and the watch history).
	if id, ok := w.findMoved(c); ok {
		// A track moved to another album by hand stays there.
		if _, err := w.tx.ExecContext(ctx, `UPDATE track_placements SET path = ? WHERE path = (SELECT path FROM media_files WHERE id = ?)`, c.Path, id); err != nil {
			return moved, err
		}
		if err := w.updateFile(ctx, id, c, res); err != nil {
			return moved, err
		}
		return moved, w.writeStreams(ctx, id, c, res)
	}

	pl, err := w.place(ctx, c, res)
	if err != nil {
		return added, err
	}
	versionID, err := w.version(ctx, pl, c)
	if err != nil {
		return added, err
	}
	v := res.Video()
	a := res.Audio()
	r, err := w.tx.ExecContext(ctx, `INSERT INTO media_files
		(version_id, library_id, path, size, mtime, container, duration_ms, bitrate_kbps, width, height,
		 video_codec, audio_codec, hdr_format, dv_profile, part_index, probed_at, probe_json)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, strftime('%Y-%m-%dT%H:%M:%fZ', 'now'), ?)`,
		versionID, w.lib.ID, c.Path, c.Size, c.MTime, res.Container, res.DurationMS, res.BitrateKbps,
		vint(v, func(s *probe.Stream) int { return s.Width }), vint(v, func(s *probe.Stream) int { return s.Height }),
		vstr(v, func(s *probe.Stream) string { return s.Codec }), vstr(a, func(s *probe.Stream) string { return s.Codec }),
		nullStr(vstr(v, func(s *probe.Stream) string { return s.HDRFormat })), nullInt(vint(v, func(s *probe.Stream) int { return s.DVProfile })),
		pl.Part, string(res.Raw))
	if err != nil {
		return added, err
	}
	fileID, _ := r.LastInsertId()
	if _, err := w.tx.ExecContext(ctx, `UPDATE items SET duration_ms = MAX(COALESCE(duration_ms, 0), ?) WHERE id = ?`, res.DurationMS, pl.ItemID); err != nil {
		return added, err
	}
	return added, w.writeStreams(ctx, fileID, c, res)
}

func (w *writer) findMoved(c candidate) (int64, bool) {
	base := strings.ToLower(filepath.Base(c.Path))
	for p, e := range w.missing {
		if e.Size == c.Size && strings.ToLower(filepath.Base(p)) == base {
			delete(w.missing, p)
			return e.ID, true
		}
	}
	return 0, false
}

func (w *writer) updateFile(ctx context.Context, id int64, c candidate, res *probe.Result) error {
	v, a := res.Video(), res.Audio()
	// A file whose content changed (not one only moved) is checked again (Check files).
	_, err := w.tx.ExecContext(ctx, `UPDATE media_files SET
		checked_at = CASE WHEN size = ? AND mtime = ? THEN checked_at END,
		check_error = CASE WHEN size = ? AND mtime = ? THEN check_error END,
		timing_checked_at = CASE WHEN size = ? AND mtime = ? THEN timing_checked_at END,
		timing_error = CASE WHEN size = ? AND mtime = ? THEN timing_error END,
		path = ?, size = ?, mtime = ?, container = ?, duration_ms = ?,
		bitrate_kbps = ?, width = ?, height = ?, video_codec = ?, audio_codec = ?, hdr_format = ?, dv_profile = ?,
		available = 1, missing_since = NULL, probed_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now'), probe_json = ? WHERE id = ?`,
		c.Size, c.MTime, c.Size, c.MTime, c.Size, c.MTime, c.Size, c.MTime,
		c.Path, c.Size, c.MTime, res.Container, res.DurationMS, res.BitrateKbps,
		vint(v, func(s *probe.Stream) int { return s.Width }), vint(v, func(s *probe.Stream) int { return s.Height }),
		vstr(v, func(s *probe.Stream) string { return s.Codec }), vstr(a, func(s *probe.Stream) string { return s.Codec }),
		nullStr(vstr(v, func(s *probe.Stream) string { return s.HDRFormat })), nullInt(vint(v, func(s *probe.Stream) int { return s.DVProfile })),
		string(res.Raw), id)
	return err
}

// version returns the media version for a newly placed file: multi-part files share a
// version; any other additional file of the same item becomes its own version.
func (w *writer) version(ctx context.Context, pl placement, c candidate) (int64, error) {
	if pl.Part > 0 {
		var id int64
		err := w.tx.QueryRowContext(ctx, `SELECT v.id FROM media_versions v JOIN media_files f ON f.version_id = v.id
			WHERE v.item_id = ? AND v.label = ? AND f.part_index > 0 AND f.path LIKE ? ESCAPE '\' LIMIT 1`,
			pl.ItemID, pl.Label, likePrefix(filepath.Dir(c.Path))+"%").Scan(&id)
		if err == nil {
			return id, nil
		}
		if err != sql.ErrNoRows {
			return 0, err
		}
	}
	r, err := w.tx.ExecContext(ctx, `INSERT INTO media_versions(item_id, label) VALUES (?, ?)`, pl.ItemID, pl.Label)
	if err != nil {
		return 0, err
	}
	return r.LastInsertId()
}

// writeStreams replaces the file's streams, chapters and sidecars.
func (w *writer) writeStreams(ctx context.Context, fileID int64, c candidate, res *probe.Result) error {
	for _, q := range []string{
		`DELETE FROM streams WHERE file_id = ?`,
		`DELETE FROM markers WHERE file_id = ? AND kind = 'chapter' AND source = 'file'`,
		`DELETE FROM sidecars WHERE file_id = ?`,
	} {
		if _, err := w.tx.ExecContext(ctx, q, fileID); err != nil {
			return err
		}
	}
	for _, s := range res.Streams {
		if s.AttachedPic {
			continue
		}
		if _, err := w.tx.ExecContext(ctx, `INSERT INTO streams
			(file_id, stream_index, kind, codec, profile, level, language, title, is_default, is_forced, is_hearing_impaired,
			 channels, channel_layout, sample_rate, bitrate_kbps, width, height, frame_rate, bit_depth, color_transfer, color_primaries)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
			fileID, s.Index, s.Kind, s.Codec, nullStr(s.Profile), nullInt(s.Level), nullStr(s.Language), nullStr(s.Title),
			s.Default, s.Forced, s.HearingImpaired, nullInt(s.Channels), nullStr(s.ChannelLayout), nullInt(s.SampleRate),
			nullInt(s.BitrateKbps), nullInt(s.Width), nullInt(s.Height), nullFloat(s.FrameRate), nullInt(s.BitDepth),
			nullStr(s.ColorTransfer), nullStr(s.ColorPrimaries)); err != nil {
			return err
		}
	}
	// Languages Soundprint heard on this file's audio before (PLAY-19), while it's the same file.
	if err := db.ReapplySpokenLanguages(ctx, w.tx, fileID); err != nil {
		return err
	}
	dirFiles := w.dirs[filepath.Dir(c.Path)]
	if w.lib.Type != library.Music {
		sidecars := map[string][2]int64{}
		for _, sf := range findSubtitles(c.Path, dirFiles) {
			if _, err := w.tx.ExecContext(ctx, `INSERT INTO streams
				(file_id, kind, codec, language, title, is_default, is_forced, is_hearing_impaired, external_path)
				VALUES (?, 'subtitle', ?, ?, ?, ?, ?, ?, ?)`,
				fileID, sf.Codec, nullStr(sf.Language), nullStr(sf.Title), sf.Default, sf.Forced, sf.HearingImpaired, sf.Path); err != nil {
				return err
			}
			if sf.Language == "" {
				if fi, err := os.Stat(sf.Path); err == nil {
					sidecars[sf.Path] = [2]int64{fi.Size(), fi.ModTime().Unix()}
				}
			}
		}
		// Subtitle languages read from their text before (PLAY-20), while the files are the same.
		if err := db.ReapplySubtitleLanguages(ctx, w.tx, fileID, sidecars); err != nil {
			return err
		}
		// Subtitles downloaded from OpenSubtitles live outside the (read-only) media folder.
		if _, err := w.tx.ExecContext(ctx, `INSERT INTO streams (file_id, kind, codec, language, title, is_hearing_impaired, external_path)
			SELECT file_id, 'subtitle', 'subrip', language, title, hearing_impaired, path FROM downloaded_subtitles WHERE file_id = ?`, fileID); err != nil {
			return err
		}
	} else if lrc := findSidecar(c.Path, dirFiles, "lrc"); lrc != "" {
		if _, err := w.tx.ExecContext(ctx, `INSERT OR REPLACE INTO sidecars(file_id, kind, path) VALUES (?, 'lyrics', ?)`, fileID, lrc); err != nil {
			return err
		}
	}
	for _, ch := range res.Chapters {
		if _, err := w.tx.ExecContext(ctx, `INSERT INTO markers(file_id, kind, title, start_ms, end_ms, source) VALUES (?, 'chapter', ?, ?, ?, 'file')`,
			fileID, nullStr(ch.Title), ch.StartMS, ch.EndMS); err != nil {
			return err
		}
	}
	return nil
}

// finish removes the files this scan found gone (in the folders it could read), tidies the
// library (see Tidy: titles left without files go, with their watch history) and commits.
// It returns how many titles were removed.
func (w *writer) finish(ctx context.Context) (int, error) {
	if err := w.ensure(ctx); err != nil {
		return 0, err
	}
	now := w.now
	if now.IsZero() {
		now = time.Now()
	}
	for _, e := range w.missing {
		if _, err := w.tx.ExecContext(ctx, `UPDATE media_files SET available = 0, missing_since = COALESCE(missing_since, ?) WHERE id = ?`,
			sqlTime(now), e.ID); err != nil {
			return 0, err
		}
	}
	removed, err := removeMissing(ctx, w.tx, w.lib.ID, w.liveRoots, "")
	if err != nil {
		return 0, err
	}
	if _, err := w.tx.ExecContext(ctx, `UPDATE libraries SET last_scanned_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now') WHERE id = ?`, w.lib.ID); err != nil {
		return 0, err
	}
	err = w.tx.Commit()
	w.tx = nil
	return removed, err
}

// Tidy removes a library's versions and items left without files (and seasons, shows,
// albums and artists left empty), then recomputes availability and child counts. Scans
// run it at the end; deleting a file runs it too.
func Tidy(ctx context.Context, tx *sql.Tx, libID int64) error { return tidy(ctx, tx, libID) }

func tidy(ctx context.Context, tx *sql.Tx, lib int64) error {
	steps := []string{
		// Versions and leaf items whose files are all gone from the database.
		`DELETE FROM media_versions WHERE item_id IN (SELECT id FROM items WHERE library_id = ?1)
			AND NOT EXISTS (SELECT 1 FROM media_files f WHERE f.version_id = media_versions.id)`,
		`DELETE FROM items WHERE library_id = ?1 AND type IN ('movie','episode','track','video')
			AND NOT EXISTS (SELECT 1 FROM media_versions v WHERE v.item_id = items.id)`,
		// Containers left empty.
		`DELETE FROM items WHERE library_id = ?1 AND type IN ('season','album')
			AND NOT EXISTS (SELECT 1 FROM items c WHERE c.parent_id = items.id)`,
		`DELETE FROM items WHERE library_id = ?1 AND type IN ('show','artist')
			AND NOT EXISTS (SELECT 1 FROM items c WHERE c.parent_id = items.id AND c.extra_type IS NULL)`,
		// Availability bubbles up from files.
		`UPDATE items SET available = EXISTS (SELECT 1 FROM media_versions v JOIN media_files f ON f.version_id = v.id
			WHERE v.item_id = items.id AND f.available = 1)
			WHERE library_id = ?1 AND type IN ('movie','episode','track','video')`,
		`UPDATE items SET available = EXISTS (SELECT 1 FROM items c WHERE c.parent_id = items.id AND c.available = 1)
			WHERE library_id = ?1 AND type IN ('season','album')`,
		`UPDATE items SET available = EXISTS (SELECT 1 FROM items c WHERE c.parent_id = items.id AND c.available = 1 AND c.extra_type IS NULL)
			WHERE library_id = ?1 AND type IN ('show','artist')`,
		// Counts.
		`UPDATE items SET
			child_count = (SELECT COUNT(*) FROM items c WHERE c.parent_id = items.id),
			leaf_count  = (SELECT COUNT(*) FROM items c WHERE c.parent_id = items.id),
			duration_ms = (SELECT SUM(duration_ms) FROM items c WHERE c.parent_id = items.id)
			WHERE library_id = ?1 AND type IN ('season','album')`,
		`UPDATE items SET
			child_count = (SELECT COUNT(*) FROM items c WHERE c.parent_id = items.id AND c.extra_type IS NULL),
			leaf_count  = (SELECT COUNT(*) FROM items c WHERE c.grandparent_id = items.id)
			WHERE library_id = ?1 AND type = 'show'`,
		`UPDATE items SET
			child_count = (SELECT COUNT(*) FROM items c WHERE c.parent_id = items.id),
			leaf_count  = (SELECT COUNT(*) FROM items t JOIN items a ON t.parent_id = a.id WHERE a.parent_id = items.id)
			WHERE library_id = ?1 AND type = 'artist'`,
	}
	for _, q := range steps {
		if _, err := tx.ExecContext(ctx, q, lib); err != nil {
			return err
		}
	}
	return repairEmbeddedCovers(ctx, tx, lib)
}

// repairEmbeddedCovers fixes album covers read from a song file that's no longer in the
// library (moved, renamed or deleted): the cover is read from another of the album's songs
// that has one, or, with none left, it goes and the album's best other picture is chosen.
// Left alone, such a cover can't be shown, and the album has no picture.
func repairEmbeddedCovers(ctx context.Context, tx *sql.Tx, lib int64) error {
	type stale struct {
		id, item int64
		kind     string
		selected bool
	}
	rows, err := tx.QueryContext(ctx, `SELECT a.id, a.item_id, a.kind, a.selected FROM artwork a JOIN items i ON i.id = a.item_id
		WHERE i.library_id = ? AND a.source = 'embedded'
		  AND NOT EXISTS (SELECT 1 FROM media_files f WHERE f.path = a.local_path)`, lib)
	if err != nil {
		return err
	}
	var list []stale
	for rows.Next() {
		var s stale
		if err := rows.Scan(&s.id, &s.item, &s.kind, &s.selected); err != nil {
			rows.Close()
			return err
		}
		list = append(list, s)
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		return err
	}
	for _, s := range list {
		var path string
		err := tx.QueryRowContext(ctx, `SELECT f.path FROM items t JOIN media_versions v ON v.item_id = t.id
			JOIN media_files f ON f.version_id = v.id
			WHERE t.parent_id = ? AND f.available = 1
			  AND EXISTS (SELECT 1 FROM json_each(CASE WHEN json_valid(f.probe_json) THEN f.probe_json END, '$.streams') st
				WHERE json_extract(st.value, '$.disposition.attached_pic') = 1)
			ORDER BY t.disc, t.idx, f.path LIMIT 1`, s.item).Scan(&path)
		switch {
		case err == nil:
			if _, err := tx.ExecContext(ctx, `UPDATE artwork SET local_path = ? WHERE id = ?`, path, s.id); err != nil {
				return err
			}
		case errors.Is(err, sql.ErrNoRows):
			if _, err := tx.ExecContext(ctx, `DELETE FROM artwork WHERE id = ?`, s.id); err != nil {
				return err
			}
			if s.selected {
				if _, err := tx.ExecContext(ctx, `UPDATE artwork SET selected = 1 WHERE id = (SELECT id FROM artwork
					WHERE item_id = ?1 AND kind = ?2
					ORDER BY CASE source WHEN 'local' THEN 0 WHEN 'embedded' THEN 1 WHEN 'plex' THEN 3 WHEN 'generated' THEN 9 WHEN 'frame' THEN 9 ELSE 2 END, id
					LIMIT 1)
					AND NOT EXISTS (SELECT 1 FROM artwork WHERE item_id = ?1 AND kind = ?2 AND selected = 1)`, s.item, s.kind); err != nil {
					return err
				}
			}
		default:
			return err
		}
		if _, err := tx.ExecContext(ctx, `UPDATE items SET updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now') WHERE id = ?`, s.item); err != nil {
			return err
		}
	}
	return nil
}

// ---- helpers ----

func vint(s *probe.Stream, f func(*probe.Stream) int) int {
	if s == nil {
		return 0
	}
	return f(s)
}

func vstr(s *probe.Stream, f func(*probe.Stream) string) string {
	if s == nil {
		return ""
	}
	return f(s)
}

func nullStr(s string) any {
	if s == "" {
		return nil
	}
	return s
}

func nullInt(n int) any {
	if n == 0 {
		return nil
	}
	return n
}

func nullFloat(f float64) any {
	if f == 0 {
		return nil
	}
	return f
}

func likePrefix(s string) string {
	return strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`).Replace(s) + string(filepath.Separator)
}
