// Package health finds library problems an admin can fix (ADM-11): duplicates, unmatched
// titles, missing or unreadable files, files whose frames are timed out of order, titles
// worth upgrading, playback failures, missing posters and missing subtitles. Each check is one query, so the overview stays fast on
// large libraries (joins are CROSS JOINs to fix their order, so stale planner statistics
// can't turn a lookup into a scan). Extras are left out everywhere.
package health

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"marquee/internal/bazarr"
	"marquee/internal/encode"
	"marquee/internal/frametiming"
	"marquee/internal/i18n"
)

var (
	ErrUnknownCheck = errors.New(i18n.K("unknown health check"))
	ErrNotFound     = errors.New(i18n.K("item not found"))
)

// Check is one health check with how many items it found.
type Check struct {
	ID, Title, Description string
	Severity               string // info, warning, error
	Count                  int
	Available              bool
	// Repairable: what the check finds can be repaired from Library Health (frameTiming);
	// Repairing is how many repairs are waiting or running.
	Repairable bool
	Repairing  int
}

// Issue is one thing a check found.
type Issue struct {
	ItemID, FileID int64 // FileID 0 = the item as a whole
	Path, Detail   string
	Related        []int64 // duplicates: the other copies
	// Files are the files involved, to compare: for duplicates every file of every copy
	// (movies, episodes and videos; a show's copies list none), otherwise the issue's file.
	Files []File
	// Repairable: the file can be repaired (frameTiming: an MP4 or MOV); Repair is its repair
	// when one is waiting, running or failed.
	Repairable bool
	Repair     *frametiming.State
}

// File is one file of an issue.
type File struct {
	ItemID       int64
	ItemTitle    string
	VersionLabel string
	FileID       int64
	AddedAt      string // when the file was added
}

// Service runs the checks.
type Service struct {
	DB *sql.DB
	// Bazarr feeds missingSubtitles; nil or not set up makes that check unavailable.
	Bazarr *bazarr.Service
	// Repairs gives frameTiming its repairs' progress (nil: read from the database alone).
	Repairs *frametiming.Service
}

type check struct {
	id, title, description, severity string
	// query yields item_id, file_id, path, detail, rank (higher first, then by title); detail
	// is a kind and its values, separated by sep, for Issues to put in words.
	query string
}

// Resolution classes by width or height, so letterboxed films (1920×800) count as 1080p.
const resolution = `CASE WHEN COALESCE(f.width, 0) >= 3200 OR COALESCE(f.height, 0) >= 2000 THEN '4K'
	WHEN COALESCE(f.width, 0) >= 1700 OR COALESCE(f.height, 0) >= 1000 THEN '1080p'
	WHEN COALESCE(f.width, 0) >= 1200 OR COALESCE(f.height, 0) >= 700 THEN '720p'
	ELSE 'SD' END`

// Upgrade thresholds: a title's best file is worth replacing when it is SD or 720p, or when
// its overall bitrate is low for its resolution: under 10 Mbps for 4K and 3 Mbps for 1080p
// in H.264 (and other older codecs), half that for HEVC, AV1 and VP9, which need about half
// the bitrate for the same picture.
const lowBitrate = `kbps > 0 AND kbps < (CASE res WHEN '4K' THEN 10000 ELSE 3000 END) /
	(CASE WHEN codec IN ('hevc', 'h265', 'av1', 'vp9') THEN 2 ELSE 1 END)`

// sep separates a detail's kind and values (SQLite's char(31), the unit separator).
const sep = "\x1f"

var checks = []check{
	{id: "unplayable", title: i18n.K("Unplayable files"), severity: "error",
		description: i18n.K("Files that couldn't be read (no audio or video, no duration, or ffprobe failed), and new video files that are damaged: their start or end doesn't decode, or their length is wrong."),
		query: `SELECT i.id AS item_id, f.id AS file_id, f.path AS path, CASE
			WHEN pf.error IS NOT NULL THEN 'unreadable' || char(31) || pf.error
			WHEN f.check_error IS NOT NULL THEN 'damaged' || char(31) || f.check_error
			WHEN NOT EXISTS (SELECT 1 FROM streams s WHERE s.file_id = f.id AND s.kind IN ('video', 'audio')) THEN 'noStreams'
			ELSE 'zeroDuration' END AS detail, 0 AS rank
		FROM media_files f CROSS JOIN media_versions v ON v.id = f.version_id CROSS JOIN items i ON i.id = v.item_id
		LEFT JOIN probe_failures pf ON pf.path = f.path
		WHERE f.available = 1 AND i.extra_type IS NULL AND i.type NOT IN ('photo')
			AND (pf.path IS NOT NULL OR f.check_error IS NOT NULL OR COALESCE(f.duration_ms, 0) <= 0
				OR NOT EXISTS (SELECT 1 FROM streams s WHERE s.file_id = f.id AND s.kind IN ('video', 'audio')))`},
	{id: "frameTiming", title: i18n.K("Frame timing errors"), severity: "warning",
		description: i18n.K("Video files whose frames are timed in the order they're decoded instead of the order they're shown. Played as they are, the picture stutters, so Marquee converts them while playing. Repair puts the timing right without re-encoding anything (MP4 and MOV files); the original goes to the media trash."),
		// The file being repaired comes first; the queue then works down the list (by title).
		query: `SELECT i.id AS item_id, f.id AS file_id, f.path AS path, 'timing' || char(31) || f.timing_error AS detail,
			CASE WHEN r.state = 'running' THEN 1 ELSE 0 END AS rank
		FROM media_files f CROSS JOIN media_versions v ON v.id = f.version_id CROSS JOIN items i ON i.id = v.item_id
		LEFT JOIN timing_repairs r ON r.file_id = f.id
		WHERE f.timing_error IS NOT NULL AND f.available = 1 AND i.extra_type IS NULL`},
	{id: "playbackErrors", title: i18n.K("Playback errors"), severity: "error",
		description: i18n.K("Titles that failed to play in the last 30 days."),
		query: `SELECT pe.item_id AS item_id, pe.file_id AS file_id, f.path AS path,
			'playback' || char(31) || pe.n || char(31) || pe.message AS detail,
			julianday(pe.at) AS rank
		FROM (SELECT item_id, file_id, message, at, COUNT(*) OVER (PARTITION BY item_id) AS n,
				ROW_NUMBER() OVER (PARTITION BY item_id ORDER BY at DESC, id DESC) AS rn
			FROM playback_errors WHERE at >= strftime('%Y-%m-%dT%H:%M:%fZ', 'now', '-30 days')) pe
		CROSS JOIN items i ON i.id = pe.item_id LEFT JOIN media_files f ON f.id = pe.file_id
		WHERE pe.rn = 1 AND i.extra_type IS NULL`},
	{id: "duplicates", title: i18n.K("Duplicates"), severity: "warning",
		description: i18n.K("The same film or show more than once in a library, or a title with two files of the same resolution and edition."),
		query: `SELECT item_id, MAX(file_id) AS file_id, MAX(path) AS path, MAX(detail) AS detail, 0 AS rank FROM (
			SELECT i.id AS item_id, NULL AS file_id, NULL AS path, 'copies' || char(31) || (COUNT(DISTINCT j.id) + 1) AS detail
			FROM (SELECT provider, value FROM external_ids WHERE provider IN ('tmdb', 'imdb')
				GROUP BY provider, value HAVING COUNT(*) > 1) d
			CROSS JOIN external_ids e ON e.provider = d.provider AND e.value = d.value
			CROSS JOIN items i ON i.id = e.item_id
			CROSS JOIN external_ids e2 ON e2.provider = d.provider AND e2.value = d.value AND e2.item_id <> i.id
			CROSS JOIN items j ON j.id = e2.item_id
			WHERE i.type IN ('movie', 'show') AND i.extra_type IS NULL
				AND j.library_id = i.library_id AND j.type = i.type AND j.extra_type IS NULL
			GROUP BY i.id
			UNION ALL
			SELECT i.id, f2.id, f2.path, 'files' || char(31) || ` + resolution + ` || char(31) || v.label
			FROM (SELECT item_id FROM media_versions GROUP BY item_id HAVING COUNT(*) > 1) m
			CROSS JOIN items i ON i.id = m.item_id
			CROSS JOIN media_versions v ON v.item_id = m.item_id
			CROSS JOIN media_versions v2 ON v2.item_id = m.item_id AND v2.id > v.id AND v2.label = v.label
			CROSS JOIN media_files f ON f.version_id = v.id
			CROSS JOIN media_files f2 ON f2.version_id = v2.id
			WHERE i.type IN ('movie', 'episode') AND i.extra_type IS NULL
				AND f.part_index = 0 AND f.available = 1 AND f2.part_index = 0 AND f2.available = 1
				AND ` + resolution + ` = ` + strings.ReplaceAll(resolution, "f.", "f2.") + `
		) GROUP BY item_id`},
	{id: "unmatched", title: i18n.K("Unmatched"), severity: "warning",
		description: i18n.K("Movies, shows, artists and albums without online metadata. Fix the match from the title's menu."),
		query: `SELECT i.id AS item_id, NULL AS file_id, NULL AS path,
			CASE i.match_state WHEN 'failed' THEN 'matchFailed' ELSE 'notMatched' END AS detail, 0 AS rank
		FROM items i WHERE i.type IN ('movie', 'show', 'artist', 'album') AND i.match_state IN ('unmatched', 'failed') AND i.extra_type IS NULL`},
	{id: "missingSubtitles", title: i18n.K("Missing subtitles"), severity: "warning",
		description: i18n.K("Movies and episodes still missing subtitles their Bazarr language profile asks for.")},
	{id: "upgrades", title: i18n.K("Upgrade candidates"), severity: "info",
		description: i18n.K("Movies and episodes whose best file is SD or 720p, or has a low bitrate for its resolution."),
		query: `SELECT item_id, file_id, path, 'upgrade' || char(31) || res || char(31) || kbps AS detail, 0 AS rank
		FROM (SELECT i.id AS item_id, f.id AS file_id, f.path, COALESCE(f.bitrate_kbps, 0) AS kbps, LOWER(COALESCE(f.video_codec, '')) AS codec,
				CASE WHEN ` + resolution + ` = 'SD' THEN COALESCE(f.height, 0) || 'p' ELSE ` + resolution + ` END AS res,
				ROW_NUMBER() OVER (PARTITION BY i.id ORDER BY COALESCE(f.width, 0) * COALESCE(f.height, 0) DESC, COALESCE(f.bitrate_kbps, 0) DESC) AS rn
			FROM items i CROSS JOIN media_versions v ON v.item_id = i.id CROSS JOIN media_files f ON f.version_id = v.id AND f.part_index = 0
			WHERE i.type IN ('movie', 'episode') AND i.extra_type IS NULL AND f.available = 1 AND COALESCE(f.width, 0) > 0)
		WHERE rn = 1 AND (res NOT IN ('4K', '1080p') OR (` + lowBitrate + `))`},
	{id: "missingArtwork", title: i18n.K("Missing artwork"), severity: "info",
		description: i18n.K("Movies, shows and albums without a poster."),
		query: `SELECT i.id AS item_id, NULL AS file_id, NULL AS path, 'noPoster' AS detail, 0 AS rank FROM items i
		WHERE i.type IN ('movie', 'show', 'album') AND i.extra_type IS NULL
			AND NOT EXISTS (SELECT 1 FROM artwork a WHERE a.item_id = i.id AND a.kind = 'poster' AND a.selected = 1)`},
}

func find(id string) (check, bool) {
	for _, c := range checks {
		if c.id == id {
			return c, true
		}
	}
	return check{}, false
}

// Valid reports whether id names a check.
func Valid(id string) bool { _, ok := find(id); return ok }

const notIgnored = ` WHERE NOT EXISTS (SELECT 1 FROM health_ignored h WHERE h.check_id = ? AND h.item_id = x.item_id)`

// Checks runs every check's count.
func (s *Service) Checks(ctx context.Context) ([]Check, error) {
	out := make([]Check, 0, len(checks))
	for _, c := range checks {
		ck := Check{ID: c.id, Title: i18n.T(ctx, c.title), Description: i18n.T(ctx, c.description), Severity: c.severity, Available: true}
		if c.query == "" {
			list, err := s.wanted(ctx, 20*time.Second)
			ck.Count, ck.Available = len(list), err == nil
		} else if err := s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM (`+c.query+`) x`+notIgnored, c.id).Scan(&ck.Count); err != nil {
			return nil, err
		}
		if c.id == "frameTiming" {
			ck.Repairable = true
			s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM timing_repairs WHERE state IN ('queued', 'running')`).Scan(&ck.Repairing)
		}
		out = append(out, ck)
	}
	return out, nil
}

// Issues pages through what one check found, ignored items left out.
func (s *Service) Issues(ctx context.Context, id string, offset, limit int) ([]Issue, int, error) {
	c, ok := find(id)
	if !ok {
		return nil, 0, ErrUnknownCheck
	}
	if c.query == "" {
		list, err := s.wanted(ctx, bazarr.ListTimeout)
		if err != nil {
			return nil, 0, err
		}
		return page(list, offset, limit), len(list), nil
	}
	var total int
	if err := s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM (`+c.query+`) x`+notIgnored, c.id).Scan(&total); err != nil {
		return nil, 0, err
	}
	rows, err := s.DB.QueryContext(ctx, `SELECT x.item_id, COALESCE(x.file_id, 0), COALESCE(x.path, ''), x.detail
		FROM (`+c.query+`) x CROSS JOIN items i ON i.id = x.item_id`+
		strings.Replace(notIgnored, " WHERE", " AND", 1)+`
		ORDER BY x.rank DESC, i.sort_title COLLATE NOCASE, i.id, x.file_id LIMIT ? OFFSET ?`, c.id, limit, offset)
	if err != nil {
		return nil, 0, err
	}
	defer rows.Close()
	var out []Issue
	for rows.Next() {
		var is Issue
		if err := rows.Scan(&is.ItemID, &is.FileID, &is.Path, &is.Detail); err != nil {
			return nil, 0, err
		}
		is.Detail = clip(detail(ctx, is.Detail), 300)
		out = append(out, is)
	}
	if err := rows.Err(); err != nil {
		return nil, 0, err
	}
	if id == "duplicates" {
		if err := s.related(ctx, out); err != nil {
			return nil, 0, err
		}
	}
	if id == "frameTiming" {
		if err := s.repairs(ctx, out); err != nil {
			return nil, 0, err
		}
	}
	return out, total, s.files(ctx, id, out)
}

// files fills in each issue's files: for duplicates every file of the item and its other
// copies, for other checks the file the issue names.
func (s *Service) files(ctx context.Context, checkID string, issues []Issue) error {
	const cols = `SELECT i.id, i.title, v.label, f.id, f.created_at FROM items i
		CROSS JOIN media_versions v ON v.item_id = i.id CROSS JOIN media_files f ON f.version_id = v.id`
	for k := range issues {
		is := &issues[k]
		var q string
		var args []any
		switch {
		case checkID == "duplicates":
			ids := append([]int64{is.ItemID}, is.Related...)
			q = cols + ` WHERE i.id IN (?` + strings.Repeat(",?", len(ids)-1) + `)
				ORDER BY i.id <> ?, i.id, v.id, f.part_index, f.id`
			for _, id := range ids {
				args = append(args, id)
			}
			args = append(args, is.ItemID)
		case is.FileID > 0:
			q, args = cols+` WHERE f.id = ?`, []any{is.FileID}
		default:
			continue
		}
		rows, err := s.DB.QueryContext(ctx, q, args...)
		if err != nil {
			return err
		}
		for rows.Next() {
			var f File
			if err := rows.Scan(&f.ItemID, &f.ItemTitle, &f.VersionLabel, &f.FileID, &f.AddedAt); err != nil {
				rows.Close()
				return err
			}
			is.Files = append(is.Files, f)
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return err
		}
	}
	return nil
}

// related fills in the other copies of duplicated titles.
func (s *Service) related(ctx context.Context, issues []Issue) error {
	for k := range issues {
		rows, err := s.DB.QueryContext(ctx, `SELECT DISTINCT j.id FROM items i
			JOIN external_ids e ON e.item_id = i.id AND e.provider IN ('tmdb', 'imdb')
			JOIN external_ids e2 ON e2.provider = e.provider AND e2.value = e.value AND e2.item_id <> i.id
			JOIN items j ON j.id = e2.item_id AND j.library_id = i.library_id AND j.type = i.type AND j.extra_type IS NULL
			WHERE i.id = ? ORDER BY j.id`, issues[k].ItemID)
		if err != nil {
			return err
		}
		for rows.Next() {
			var id int64
			if rows.Scan(&id) == nil {
				issues[k].Related = append(issues[k].Related, id)
			}
		}
		rows.Close()
		if err := rows.Err(); err != nil {
			return err
		}
	}
	return nil
}

// wanted is Bazarr's list of items missing subtitles, ignored ones left out.
func (s *Service) wanted(ctx context.Context, timeout time.Duration) ([]Issue, error) {
	if s.Bazarr == nil || !s.Bazarr.Configured() {
		return nil, bazarr.ErrNotConfigured
	}
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	list, err := s.Bazarr.Wanted(ctx)
	if err != nil {
		return nil, err
	}
	ignored := map[int64]bool{}
	rows, err := s.DB.QueryContext(ctx, `SELECT item_id FROM health_ignored WHERE check_id = 'missingSubtitles'`)
	if err != nil {
		return nil, err
	}
	for rows.Next() {
		var id int64
		if rows.Scan(&id) == nil {
			ignored[id] = true
		}
	}
	rows.Close()
	out := make([]Issue, 0, len(list))
	for _, w := range list {
		if !ignored[w.ItemID] {
			out = append(out, Issue{ItemID: w.ItemID, FileID: w.FileID, Path: w.Path, Detail: i18n.T(ctx, "Missing {subtitles}", "subtitles", bazarr.Describe(w.Missing))})
		}
	}
	return out, rows.Err()
}

// damage are the reasons Check files gives a damaged file (filecheck; media_files.check_error).
var damage = []string{
	i18n.K("The start doesn't decode: {error}"),
	i18n.K("The end doesn't decode: {error}"),
	i18n.K("It is {length} long; expected {expected}"),
}

// detail puts what a check's query found (a kind and its values, see check.query) in words.
func detail(ctx context.Context, raw string) string {
	kind, rest, _ := strings.Cut(raw, sep)
	vals := strings.Split(rest, sep)
	val := func(i int) string {
		if i < len(vals) {
			return vals[i]
		}
		return ""
	}
	switch kind {
	case "unreadable":
		return i18n.T(ctx, "Couldn't be read: {error}", "error", rest)
	case "damaged":
		return encode.Reword(ctx, rest, damage)
	case "noStreams":
		return i18n.T(ctx, "No audio or video streams")
	case "zeroDuration":
		return i18n.T(ctx, "Zero duration")
	case "timing":
		return frametiming.Describe(ctx, rest)
	case "playback":
		n, _ := strconv.Atoi(val(0))
		msg := strings.Join(vals[min(1, len(vals)):], sep)
		if msg == "" {
			msg = i18n.T(ctx, "Playback failed")
		}
		if n > 1 {
			return i18n.TN(ctx, "{count} error · {message}", "{count} errors · {message}", n, "message", msg)
		}
		return msg
	case "copies":
		n, _ := strconv.Atoi(val(0))
		return i18n.TN(ctx, "{count} copy in this library", "{count} copies in this library", n)
	case "files":
		if label := val(1); label != "" {
			return i18n.T(ctx, "2 files at {resolution} ({version})", "resolution", val(0), "version", label)
		}
		return i18n.T(ctx, "2 files at {resolution}", "resolution", val(0))
	case "matchFailed":
		return i18n.T(ctx, "Matching failed")
	case "notMatched":
		return i18n.T(ctx, "Not matched")
	case "upgrade":
		res := val(0)
		kbps, _ := strconv.Atoi(val(1))
		if kbps <= 0 {
			return res
		}
		rate := fmt.Sprintf("%.1f", float64(kbps)/1000)
		if res == "4K" || res == "1080p" {
			return i18n.T(ctx, "{resolution} · {rate} Mbps (low bitrate)", "resolution", res, "rate", rate)
		}
		return i18n.T(ctx, "{resolution} · {rate} Mbps", "resolution", res, "rate", rate)
	case "noPoster":
		return i18n.T(ctx, "No poster")
	}
	return raw
}

func page(list []Issue, offset, limit int) []Issue {
	if offset >= len(list) {
		return nil
	}
	return list[offset:min(len(list), offset+limit)]
}

func clip(s string, n int) string {
	if len(s) <= n {
		return s
	}
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return s[:n] + "…"
}

// Ignore stops reporting an item under a check.
func (s *Service) Ignore(ctx context.Context, checkID string, itemID int64) error {
	if !Valid(checkID) {
		return ErrUnknownCheck
	}
	var one int
	if err := s.DB.QueryRowContext(ctx, `SELECT 1 FROM items WHERE id = ?`, itemID).Scan(&one); errors.Is(err, sql.ErrNoRows) {
		return ErrNotFound
	} else if err != nil {
		return err
	}
	_, err := s.DB.ExecContext(ctx, `INSERT OR IGNORE INTO health_ignored(check_id, item_id) VALUES (?, ?)`, checkID, itemID)
	return err
}

// Unignore reports an item again.
func (s *Service) Unignore(ctx context.Context, checkID string, itemID int64) error {
	if !Valid(checkID) {
		return ErrUnknownCheck
	}
	_, err := s.DB.ExecContext(ctx, `DELETE FROM health_ignored WHERE check_id = ? AND item_id = ?`, checkID, itemID)
	return err
}

// playbackNotices are what the music player tells the server when it plays on by itself. The
// last two are failures only when they come with the player's error.
var playbackNotices = []struct {
	text      string
	withError bool
}{
	{"Music: slow connection; lighter quality from here", true},
	{"Music: stream lost; playing on from memory", true},
	{"Music: waiting for data", false},
	{"Music: paused by itself", false},
}

// PlaybackNotice says a report from an app is a notice, not a failure: the connection is slow,
// say, so the music carries on at a lighter quality. The details in brackets start with the
// player's error, if it had one, then what was buffered and whether it was in the background.
func PlaybackNotice(msg string) bool {
	for _, n := range playbackNotices {
		rest, ok := strings.CutPrefix(msg, n.text)
		if !ok {
			continue
		}
		detail := strings.TrimPrefix(strings.TrimSpace(rest), "[")
		return n.withError || detail == "" || strings.HasPrefix(detail, "buffered ") || strings.HasPrefix(detail, "in the background")
	}
	return false
}

// RecordPlaybackError stores a failure an app reported (the same one repeated within a
// minute counts once), and forgets ones over 30 days old.
func RecordPlaybackError(ctx context.Context, db *sql.DB, itemID, fileID int64, message string) error {
	var file any
	if fileID > 0 {
		file = fileID
	}
	message = clip(strings.TrimSpace(message), 500)
	if _, err := db.ExecContext(ctx, `INSERT INTO playback_errors(item_id, file_id, message)
		SELECT id, ?, ? FROM items WHERE id = ? AND NOT EXISTS (SELECT 1 FROM playback_errors
			WHERE item_id = ? AND message = ? AND at > strftime('%Y-%m-%dT%H:%M:%fZ', 'now', '-1 minute'))`,
		file, message, itemID, itemID, message); err != nil {
		return err
	}
	_, err := db.ExecContext(ctx, `DELETE FROM playback_errors WHERE at < strftime('%Y-%m-%dT%H:%M:%fZ', 'now', '-30 days')`)
	return err
}

// repairs fills in which frame timing issues can be repaired, and their repairs.
func (s *Service) repairs(ctx context.Context, issues []Issue) error {
	var ids []int64
	for _, is := range issues {
		ids = append(ids, is.FileID)
	}
	var live func(int64) (float64, bool)
	if s.Repairs != nil {
		live = s.Repairs.Live
	}
	states, err := frametiming.States(ctx, s.DB, ids, live)
	if err != nil {
		return err
	}
	for k := range issues {
		is := &issues[k]
		var container string
		s.DB.QueryRowContext(ctx, `SELECT COALESCE(container, '') FROM media_files WHERE id = ?`, is.FileID).Scan(&container)
		is.Repairable = frametiming.Repairable(container, is.Path)
		if st, ok := states[is.FileID]; ok {
			st.Error = frametiming.Describe(ctx, st.Error)
			is.Repair = &st
		}
	}
	return nil
}
