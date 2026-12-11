package dj

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"strings"

	"marquee/internal/items"
)

// Playable reports whether the Mac app can play a file as it is: macOS decodes MP3, AAC,
// ALAC, FLAC, WAV and AIFF. Nothing is ever converted (that would misrepresent a track's
// quality), so other formats are flagged as unsupported and never loaded.
func Playable(container, codec string) bool {
	codec = strings.ToLower(codec)
	switch strings.ToLower(container) {
	case "mp3":
		return codec == "mp3"
	case "mp4", "m4a":
		return codec == "aac" || codec == "alac"
	case "flac":
		return codec == "flac"
	case "wav", "aiff":
		return strings.HasPrefix(codec, "pcm_")
	}
	return false
}

// FormatName is how a file's format is shown when it's unsupported ("Ogg Vorbis", "WMA").
func FormatName(container, codec string) string {
	switch strings.ToLower(codec) {
	case "vorbis":
		return "Ogg Vorbis"
	case "opus":
		return "Opus"
	case "ape":
		return "APE"
	case "wavpack":
		return "WavPack"
	case "wmav1", "wmav2", "wmapro", "wmalossless":
		return "WMA"
	case "dsd_lsbf", "dsd_msbf", "dsd_lsbf_planar", "dsd_msbf_planar":
		return "DSD"
	case "mp3":
		return "MP3"
	case "aac":
		return "AAC"
	case "alac":
		return "ALAC"
	case "flac":
		return "FLAC"
	}
	if strings.HasPrefix(strings.ToLower(codec), "pcm_") {
		return strings.ToUpper(container)
	}
	if codec != "" {
		return strings.ToUpper(codec)
	}
	return strings.ToUpper(container)
}

// Track is a track as the DJ app lists it.
type Track struct {
	ID, AlbumID, ArtistID, FileID int64
	Title, Artist, Album          string
	DurationMs                    int64
	Year                          int
	Genres                        []string
	ArtworkID                     int64
	Container, Codec              string
	BitrateKbps, SampleRate       int
	BitDepth                      int
	TrackGainDb                   *float64
	MusicBrainzID                 string
	// Analysis: "ready", "pending" (not analysed yet) or "failed".
	Analysis string
	// BPM, Key, Camelot and Energy are from the DJ analysis, or Soundprint's rougher
	// estimate (Estimated) before it. Energy is a 0–1 level among the library's tracks.
	BPM       *float64
	Key       string
	Camelot   string
	Energy    *float64
	Estimated bool
	// AddedAt: when it was added to the library (RFC 3339).
	AddedAt   string
	rawEnergy *float64
	energyOf  energySource
}

// EnergySource is the track's own energy measurement and where it's from: unlike Energy, a
// level among the library's tracks, it only changes when the track is analysed again.
func (t Track) EnergySource() string {
	if t.rawEnergy == nil {
		return ""
	}
	return fmt.Sprintf("%d:%.6g", t.energyOf, *t.rawEnergy)
}

// Playable reports whether the app can load the track (see the function Playable).
func (t Track) Playable() bool { return Playable(t.Container, t.Codec) }

// Format is the track's format as people know it.
func (t Track) Format() string { return FormatName(t.Container, t.Codec) }

// Query filters and sorts the track list.
type Query struct {
	Access         items.Access
	LibraryID      int64
	IDs            []int64
	Text           string
	BPMMin, BPMMax float64
	Camelot        []string
	EnergyMin      float64 // 0–1 levels; 0 and 1 = no limit
	EnergyMax      float64
	Genre          string
	Playable       *bool
	Analysed       *bool
	Sort           string // title, artist, album, bpm, key, energy, duration, added (default title)
	Desc           bool
	Limit, Offset  int
}

var trackSelect = `SELECT i.id, COALESCE(i.parent_id, 0), COALESCE(i.grandparent_id, 0), f.id, i.title,
	COALESCE(NULLIF(i.artist_credit, ''), g.title, ''), COALESCE(p.title, ''), COALESCE(i.duration_ms, f.duration_ms, 0),
	COALESCE(i.year, p.year, 0),
	COALESCE((SELECT group_concat(t.name, char(31)) FROM item_tags it JOIN tags t ON t.id = it.tag_id
		WHERE t.kind = 'genre' AND it.item_id IN (i.id, p.id, g.id)), ''),
	COALESCE((SELECT id FROM artwork WHERE item_id = p.id AND kind = 'poster' AND selected = 1 LIMIT 1),
		(SELECT id FROM artwork WHERE item_id = i.id AND kind IN ('poster','thumb') AND selected = 1 LIMIT 1), 0),
	COALESCE(f.container, ''), COALESCE(f.audio_codec, ''), COALESCE(f.bitrate_kbps, 0),
	COALESCE((SELECT sample_rate FROM streams WHERE file_id = f.id AND kind = 'audio' LIMIT 1), 0),
	COALESCE((SELECT bit_depth FROM streams WHERE file_id = f.id AND kind = 'audio' LIMIT 1), 0),
	f.track_gain_db, COALESCE((SELECT value FROM external_ids WHERE item_id = i.id AND provider = 'musicbrainz'), ''),
	CASE WHEN d.item_id IS NULL OR d.file_id != f.id OR ` + transientSQL("d.error") + ` THEN 'pending' WHEN d.error IS NOT NULL THEN 'failed' ELSE 'ready' END,
	d.bpm, COALESCE(d.musical_key, ''), COALESCE(d.camelot, ''), d.energy,
	sp.bpm, COALESCE(sp.musical_key, ''), COALESCE(sp.mode, ''), sp.energy, i.added_at`

const trackFrom = ` FROM items i LEFT JOIN items p ON p.id = i.parent_id LEFT JOIN items g ON g.id = i.grandparent_id
	JOIN media_files f ON f.id = (SELECT f2.id FROM media_versions v2 JOIN media_files f2 ON f2.version_id = v2.id
		WHERE v2.item_id = i.id AND f2.part_index = 0 ORDER BY f2.available DESC, f2.id LIMIT 1)
	LEFT JOIN dj_analysis d ON d.item_id = i.id
	LEFT JOIN soundprint sp ON sp.item_id = i.id AND sp.error IS NULL`

func (s *Service) scanTrack(ctx context.Context, r interface{ Scan(...any) error }) (Track, error) {
	var t Track
	var genres string
	var dBPM, dEnergy, spBPM, spE, gain sql.NullFloat64
	var spKey, spMode string
	err := r.Scan(&t.ID, &t.AlbumID, &t.ArtistID, &t.FileID, &t.Title, &t.Artist, &t.Album, &t.DurationMs, &t.Year, &genres,
		&t.ArtworkID, &t.Container, &t.Codec, &t.BitrateKbps, &t.SampleRate, &t.BitDepth, &gain, &t.MusicBrainzID,
		&t.Analysis, &dBPM, &t.Key, &t.Camelot, &dEnergy, &spBPM, &spKey, &spMode, &spE, &t.AddedAt)
	if err != nil {
		return t, err
	}
	if genres != "" {
		seen := map[string]bool{}
		for _, g := range strings.Split(genres, "\x1f") {
			if !seen[g] {
				seen[g] = true
				t.Genres = append(t.Genres, g)
			}
		}
	}
	if gain.Valid {
		t.TrackGainDb = &gain.Float64
	}
	if t.Analysis == "ready" && dBPM.Valid {
		t.BPM = &dBPM.Float64
		if dEnergy.Valid {
			t.rawEnergy = &dEnergy.Float64
		}
	} else {
		t.Key, t.Camelot = "", ""
		if spBPM.Valid && spBPM.Float64 > 0 {
			b := foldBPM(spBPM.Float64)
			t.BPM, t.Estimated = &b, true
		}
		if spKey != "" && spMode != "" {
			t.Key = spKey + " " + spMode
			t.Camelot = Camelot(spKey, spMode)
			t.Estimated = true
		}
		if spE.Valid {
			t.rawEnergy, t.energyOf = &spE.Float64, spEnergy
			t.Estimated = true
		}
	}
	if t.rawEnergy != nil {
		lvl := s.EnergyLevel(ctx, *t.rawEnergy, t.energyOf)
		t.Energy = &lvl
	}
	return t, nil
}

// where builds the list's conditions.
func (s *Service) where(ctx context.Context, q Query) (string, []any) {
	ac, args := q.Access.Clause()
	conds := []string{"i.type = 'track'", ac}
	if q.LibraryID > 0 {
		conds = append(conds, "i.library_id = ?")
		args = append(args, q.LibraryID)
	}
	if q.IDs != nil {
		if len(q.IDs) == 0 {
			conds = append(conds, "0")
		} else {
			conds = append(conds, "i.id IN ("+placeholders(len(q.IDs))+")")
			for _, id := range q.IDs {
				args = append(args, id)
			}
		}
	}
	if t := strings.TrimSpace(q.Text); t != "" {
		like := "%" + strings.ReplaceAll(strings.ReplaceAll(t, "%", ""), "_", "") + "%"
		conds = append(conds, "(i.title LIKE ? OR COALESCE(i.artist_credit, g.title, '') LIKE ? OR COALESCE(p.title, '') LIKE ?)")
		args = append(args, like, like, like)
	}
	bpm := "COALESCE(CASE WHEN d.file_id = f.id AND d.error IS NULL THEN d.bpm END, sp.bpm)"
	if q.BPMMin > 0 {
		conds = append(conds, bpm+" >= ?")
		args = append(args, q.BPMMin)
	}
	if q.BPMMax > 0 {
		conds = append(conds, bpm+" <= ?")
		args = append(args, q.BPMMax)
	}
	if len(q.Camelot) > 0 {
		conds = append(conds, "d.camelot IN ("+placeholders(len(q.Camelot))+")")
		for _, c := range q.Camelot {
			args = append(args, strings.ToUpper(c))
		}
	}
	// Each energy against the level's raw value in its own measurement.
	djOK := "(d.file_id = f.id AND d.error IS NULL AND d.energy IS NOT NULL)"
	if q.EnergyMin > 0 {
		conds = append(conds, "(CASE WHEN "+djOK+" THEN d.energy >= ? ELSE sp.energy >= ? END)")
		args = append(args, s.RawEnergy(ctx, q.EnergyMin, djEnergy, true), s.RawEnergy(ctx, q.EnergyMin, spEnergy, true))
	}
	if q.EnergyMax > 0 && q.EnergyMax < 1 {
		conds = append(conds, "(CASE WHEN "+djOK+" THEN d.energy <= ? ELSE sp.energy <= ? END)")
		args = append(args, s.RawEnergy(ctx, q.EnergyMax, djEnergy, false), s.RawEnergy(ctx, q.EnergyMax, spEnergy, false))
	}
	if q.Genre != "" {
		conds = append(conds, `EXISTS (SELECT 1 FROM item_tags it JOIN tags t ON t.id = it.tag_id WHERE t.kind = 'genre'
			AND it.item_id IN (i.id, p.id, g.id) AND t.name = ? COLLATE NOCASE)`)
		args = append(args, q.Genre)
	}
	if q.Analysed != nil {
		ok := "(d.file_id = f.id AND d.error IS NULL)"
		if *q.Analysed {
			conds = append(conds, ok)
		} else {
			conds = append(conds, "NOT COALESCE("+ok+", 0)")
		}
	}
	if q.Playable != nil {
		p := playableSQL
		if !*q.Playable {
			p = "NOT " + p
		}
		conds = append(conds, p)
	}
	return strings.Join(conds, " AND "), args
}

// playableSQL is Playable in SQL.
const playableSQL = `(CASE LOWER(COALESCE(f.container, ''))
	WHEN 'mp3' THEN LOWER(COALESCE(f.audio_codec, '')) = 'mp3'
	WHEN 'mp4' THEN LOWER(COALESCE(f.audio_codec, '')) IN ('aac', 'alac')
	WHEN 'm4a' THEN LOWER(COALESCE(f.audio_codec, '')) IN ('aac', 'alac')
	WHEN 'flac' THEN LOWER(COALESCE(f.audio_codec, '')) = 'flac'
	WHEN 'wav' THEN LOWER(COALESCE(f.audio_codec, '')) LIKE 'pcm\_%' ESCAPE '\'
	WHEN 'aiff' THEN LOWER(COALESCE(f.audio_codec, '')) LIKE 'pcm\_%' ESCAPE '\'
	ELSE 0 END)`

// MaxPage is the most tracks List returns at once.
const MaxPage = 5000

// List returns a page of tracks and how many match.
func (s *Service) List(ctx context.Context, q Query) ([]Track, int, error) {
	where, args := s.where(ctx, q)
	var total int
	if err := s.DB.QueryRowContext(ctx, `SELECT COUNT(*)`+trackFrom+` WHERE `+where, args...).Scan(&total); err != nil {
		return nil, 0, err
	}
	order := map[string]string{
		"title": "i.sort_title", "artist": "COALESCE(NULLIF(i.artist_credit, ''), g.sort_title, g.title)", "album": "p.sort_title",
		"bpm": "COALESCE(CASE WHEN d.file_id = f.id AND d.error IS NULL THEN d.bpm END, sp.bpm)", "key": "d.camelot",
		"energy":   "", // below: Soundprint's estimates brought onto the DJ analysis's scale
		"duration": "COALESCE(i.duration_ms, f.duration_ms)", "added": "i.added_at",
	}[q.Sort]
	if order == "" {
		order = "i.sort_title"
	}
	dir := " ASC"
	if q.Desc {
		dir = " DESC"
	}
	if q.Sort == "energy" {
		a, b := s.energyCalibration(ctx)
		order = fmt.Sprintf("COALESCE(CASE WHEN d.file_id = f.id AND d.error IS NULL THEN d.energy END, sp.energy * %g + %g)", a, b)
	}
	if q.Sort == "key" {
		// Camelot order: 1A, 1B, 2A … 12B.
		order = "CAST(RTRIM(d.camelot, 'AB') AS INTEGER)" + dir + ", d.camelot"
	}
	// Every page joins and sorts the whole matching library, so a few large pages load a
	// 30,000-track library far faster than many small ones (DJ-3).
	limit := q.Limit
	if limit <= 0 {
		limit = 100
	}
	limit = min(limit, MaxPage)
	rows, err := s.DB.QueryContext(ctx, trackSelect+trackFrom+` WHERE `+where+` ORDER BY `+order+dir+` NULLS LAST, i.id LIMIT ? OFFSET ?`,
		append(args, limit, max(q.Offset, 0))...)
	if err != nil {
		return nil, 0, err
	}
	defer rows.Close()
	var out []Track
	for rows.Next() {
		t, err := s.scanTrack(ctx, rows)
		if err != nil {
			return nil, 0, err
		}
		out = append(out, t)
	}
	return out, total, rows.Err()
}

// All returns every track the caller can see, by id: for the DJ app's copy of the library.
func (s *Service) All(ctx context.Context, acc items.Access) ([]Track, error) {
	where, args := s.where(ctx, Query{Access: acc})
	rows, err := s.DB.QueryContext(ctx, trackSelect+trackFrom+` WHERE `+where+` ORDER BY i.id`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Track
	for rows.Next() {
		t, err := s.scanTrack(ctx, rows)
		if err != nil {
			return nil, err
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

// Get returns one track the caller can see.
func (s *Service) Get(ctx context.Context, acc items.Access, id int64) (Track, error) {
	ts, _, err := s.List(ctx, Query{Access: acc, IDs: []int64{id}, Limit: 1})
	if err != nil {
		return Track{}, err
	}
	if len(ts) == 0 {
		return Track{}, ErrNotFound
	}
	return ts[0], nil
}

// Detail is a track with everything the decks need.
type Detail struct {
	Track
	BPMConfidence, KeyConfidence float64
	BeatGrid                     *BeatGrid
	EnergyCurve                  []float32 // 0–1 levels per bar
	Sections                     []Section
	Vocals                       []Span
	CuePoints                    []Point
	Cues                         *Cues // the caller's own (nil = none)
}

// Detail returns a track's analysis and the user's cues.
func (s *Service) Detail(ctx context.Context, acc items.Access, userID, id int64) (Detail, error) {
	t, err := s.Get(ctx, acc, id)
	if err != nil {
		return Detail{}, err
	}
	d := Detail{Track: t}
	if t.Analysis == "ready" {
		var grid, secs, voc, cues sql.NullString
		var curve []byte
		var bc, kc sql.NullFloat64
		err := s.DB.QueryRowContext(ctx, `SELECT bpm_confidence, key_confidence, beat_grid, energy_curve, sections, vocals, cue_points
			FROM dj_analysis WHERE item_id = ?`, id).Scan(&bc, &kc, &grid, &curve, &secs, &voc, &cues)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return d, err
		}
		d.BPMConfidence, d.KeyConfidence = bc.Float64, kc.Float64
		if grid.Valid {
			var g BeatGrid
			if json.Unmarshal([]byte(grid.String), &g) == nil {
				d.BeatGrid = &g
			}
		}
		json.Unmarshal([]byte(secs.String), &d.Sections)
		json.Unmarshal([]byte(voc.String), &d.Vocals)
		json.Unmarshal([]byte(cues.String), &d.CuePoints)
		for _, e := range decodeCurve(curve) {
			d.EnergyCurve = append(d.EnergyCurve, float32(s.EnergyLevel(ctx, float64(e), djEnergy)))
		}
	}
	c, err := s.UserCues(ctx, userID, id)
	if err != nil {
		return d, err
	}
	d.Cues = c
	return d, nil
}

// Cues are a person's hot cues, loops and grid nudge for a track (DJ-6).
type Cues struct {
	Cues         []Cue
	GridOffsetMs float64
	// GridBPM is the person's steady tempo for the whole track, and GridDownbeatMs where they
	// put a downbeat (track prep); nil: the analysis's.
	GridBPM        *float64
	GridDownbeatMs *float64
	// FileChanged: the track's file was replaced since, so the cues may be off.
	FileChanged bool
}

type Cue struct {
	Slot        int     `json:"slot"`
	Ms          float64 `json:"ms"`
	Kind        string  `json:"kind"` // hot, loop
	LengthBeats float64 `json:"lengthBeats,omitempty"`
	Colour      string  `json:"colour,omitempty"`
	Name        string  `json:"name,omitempty"`
}

func (s *Service) UserCues(ctx context.Context, userID, itemID int64) (*Cues, error) {
	var raw string
	var fileID int64
	var c Cues
	err := s.DB.QueryRowContext(ctx, `SELECT cues, file_id, grid_offset_ms, grid_bpm, grid_downbeat_ms FROM dj_user_cues
		WHERE user_id = ? AND item_id = ?`, userID, itemID).Scan(&raw, &fileID, &c.GridOffsetMs, &c.GridBPM, &c.GridDownbeatMs)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	json.Unmarshal([]byte(raw), &c.Cues)
	var current int64
	s.DB.QueryRowContext(ctx, `SELECT f.id FROM media_versions v JOIN media_files f ON f.version_id = v.id AND f.part_index = 0
		WHERE v.item_id = ? ORDER BY f.available DESC, f.id LIMIT 1`, itemID).Scan(&current)
	c.FileChanged = current != 0 && current != fileID
	return &c, nil
}

// ErrBadCues: cues out of range (slots 1–16, kinds hot and loop, a loop's length 1/32–64 beats).
var ErrBadCues = errors.New("bad cues")

// SaveCues replaces a person's cues for a track (an empty list with no nudge removes them).
func (s *Service) SaveCues(ctx context.Context, userID int64, t Track, c Cues) (*Cues, error) {
	seen := map[int]bool{}
	for _, q := range c.Cues {
		if q.Slot < 1 || q.Slot > 16 || seen[q.Slot] || q.Ms < 0 || math.IsNaN(q.Ms) || (q.Kind != "hot" && q.Kind != "loop") ||
			(q.Kind == "loop" && (q.LengthBeats < 1.0/32 || q.LengthBeats > 64)) || len(q.Name) > 60 || len(q.Colour) > 16 {
			return nil, fmt.Errorf("%w: slot %d", ErrBadCues, q.Slot)
		}
		seen[q.Slot] = true
	}
	if math.Abs(c.GridOffsetMs) > 2000 || math.IsNaN(c.GridOffsetMs) {
		return nil, fmt.Errorf("%w: grid offset", ErrBadCues)
	}
	if b := c.GridBPM; b != nil && (math.IsNaN(*b) || *b < 20 || *b > 300) {
		return nil, fmt.Errorf("%w: grid tempo", ErrBadCues)
	}
	if d := c.GridDownbeatMs; d != nil && (math.IsNaN(*d) || *d < 0) {
		return nil, fmt.Errorf("%w: grid downbeat", ErrBadCues)
	}
	if len(c.Cues) == 0 && c.GridOffsetMs == 0 && c.GridBPM == nil && c.GridDownbeatMs == nil {
		_, err := s.DB.ExecContext(ctx, `DELETE FROM dj_user_cues WHERE user_id = ? AND item_id = ?`, userID, t.ID)
		return nil, err
	}
	raw, _ := json.Marshal(c.Cues)
	_, err := s.DB.ExecContext(ctx, `INSERT INTO dj_user_cues(user_id, item_id, file_id, cues, grid_offset_ms, grid_bpm, grid_downbeat_ms)
		VALUES (?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(user_id, item_id) DO UPDATE SET file_id = excluded.file_id, cues = excluded.cues,
			grid_offset_ms = excluded.grid_offset_ms, grid_bpm = excluded.grid_bpm, grid_downbeat_ms = excluded.grid_downbeat_ms,
			updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')`,
		userID, t.ID, t.FileID, string(raw), c.GridOffsetMs, c.GridBPM, c.GridDownbeatMs)
	if err != nil {
		return nil, err
	}
	return &Cues{Cues: c.Cues, GridOffsetMs: c.GridOffsetMs, GridBPM: c.GridBPM, GridDownbeatMs: c.GridDownbeatMs}, nil
}

// unsupportedCount counts tracks in formats the app can't play.
func (s *Service) unsupportedCount(ctx context.Context) int {
	var n int
	s.DB.QueryRowContext(ctx, `SELECT COUNT(*)`+trackFrom+` WHERE i.type = 'track' AND NOT `+playableSQL).Scan(&n)
	return n
}

// Camelot is a key's Camelot code ("A", "minor" → "8A"); "" when unknown.
func Camelot(tonic, mode string) string {
	major := map[string]int{"B": 1, "F#": 2, "Gb": 2, "C#": 3, "Db": 3, "G#": 4, "Ab": 4, "D#": 5, "Eb": 5, "A#": 6, "Bb": 6,
		"F": 7, "C": 8, "G": 9, "D": 10, "A": 11, "E": 12}
	minor := map[string]int{"G#": 1, "Ab": 1, "D#": 2, "Eb": 2, "A#": 3, "Bb": 3, "F": 4, "C": 5, "G": 6, "D": 7, "A": 8,
		"E": 9, "B": 10, "F#": 11, "Gb": 11, "C#": 12, "Db": 12}
	switch strings.ToLower(mode) {
	case "major":
		if n, ok := major[tonic]; ok {
			return fmt.Sprintf("%dB", n)
		}
	case "minor":
		if n, ok := minor[tonic]; ok {
			return fmt.Sprintf("%dA", n)
		}
	}
	return ""
}

// foldBPM puts a tempo in 70–180 BPM, where DJs count it.
func foldBPM(b float64) float64 {
	if b <= 0 {
		return b
	}
	for b < 70 {
		b *= 2
	}
	for b >= 180 {
		b /= 2
	}
	return math.Round(b*10) / 10
}
