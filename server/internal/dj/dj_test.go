package dj

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"marquee/internal/db"
	"marquee/internal/items"
	"marquee/internal/soundprint"
)

func TestPlayable(t *testing.T) {
	for _, c := range []struct {
		container, codec string
		want             bool
	}{
		{"mp3", "mp3", true}, {"mp4", "aac", true}, {"mp4", "alac", true}, {"flac", "flac", true},
		{"wav", "pcm_s16le", true}, {"aiff", "pcm_s24be", true},
		{"ogg", "vorbis", false}, {"ogg", "opus", false}, {"ape", "ape", false}, {"wv", "wavpack", false},
		{"asf", "wmav2", false}, {"dsf", "dsd_lsbf_planar", false}, {"mkv", "flac", false}, {"ogg", "flac", false},
	} {
		if got := Playable(c.container, c.codec); got != c.want {
			t.Errorf("Playable(%s, %s) = %v", c.container, c.codec, got)
		}
	}
	if FormatName("asf", "wmav2") != "WMA" || FormatName("ogg", "vorbis") != "Ogg Vorbis" {
		t.Error("format names")
	}
}

func TestCamelotAndKeys(t *testing.T) {
	if Camelot("A", "minor") != "8A" || Camelot("C", "major") != "8B" || Camelot("Bb", "minor") != "3A" || Camelot("X", "major") != "" {
		t.Error("camelot")
	}
	cases := []struct {
		a, b, rule string
		ok         bool
	}{
		{"8A", "8A", "strict", true}, {"8A", "9A", "strict", true}, {"8A", "7A", "strict", true}, {"12A", "1A", "strict", true},
		{"8A", "8B", "strict", true}, {"8A", "10A", "strict", false}, {"8A", "10A", "loose", true}, {"8A", "3B", "free", true},
	}
	for _, c := range cases {
		s, _ := keyMatch(c.a, c.b, c.rule)
		if (s >= 0) != c.ok {
			t.Errorf("keyMatch(%s, %s, %s) = %v", c.a, c.b, c.rule, s)
		}
	}
	if s1, _ := keyMatch("8A", "8A", "loose"); s1 != 1 {
		t.Error("same key should score 1")
	}
}

func TestTempoChange(t *testing.T) {
	if c, ok := tempoChange(124, 128); !ok || c < 0.03 || c > 0.033 {
		t.Errorf("124→128 = %v %v", c, ok)
	}
	if c, ok := tempoChange(128, 64); !ok || c != 0 {
		t.Errorf("half time = %v %v", c, ok)
	}
	if _, ok := tempoChange(120, 140); ok {
		t.Error("120→140 is too far")
	}
	if foldBPM(64) != 128 || foldBPM(256) != 128 {
		t.Error("fold")
	}
}

func TestCleanPlan(t *testing.T) {
	p := cleanPlan(5000, []ArcPoint{{60, 0.9}, {0, -1}, {30, 0.5}}, 30, 128, []string{"house", "Nonsense"}, []string{"House", "Techno"},
		1990, 1980, "louder", "", "  ok ")
	if p.DurationMinutes != 60 || len(p.Arc) != 3 || p.Arc[0].Minute != 0 || p.Arc[0].Energy != 0 {
		t.Errorf("arc %+v", p)
	}
	if p.Goal.BPMMin != 0 || p.Goal.BPMMax != 128 || len(p.Goal.Genres) != 1 || p.Goal.Genres[0] != "House" {
		t.Errorf("goal %+v", p.Goal)
	}
	if p.Goal.YearFrom != 1990 || p.Goal.YearTo != 0 || p.Goal.Vocals != "any" || p.Goal.KeyChanges != "loose" || p.Explanation != "ok" {
		t.Errorf("goal %+v", p.Goal)
	}
	if e := p.EnergyAt(15); e < 0.24 || e > 0.26 {
		t.Errorf("EnergyAt(15) = %v", e)
	}
}

// library builds a small music library: tracks 1–6 (MP3), 7 (WMA, unsupported).
func library(t *testing.T) *sql.DB {
	t.Helper()
	ctx := context.Background()
	dir := t.TempDir()
	d, err := db.Open(ctx, filepath.Join(dir, "t.db"), dir)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { d.Close() })
	exec := func(q string, args ...any) {
		t.Helper()
		if _, err := d.Exec(q, args...); err != nil {
			t.Fatal(q, err)
		}
	}
	exec(`INSERT INTO libraries (id, name, type) VALUES (1, 'Music', 'music'), (2, 'Other music', 'music')`)
	exec(`INSERT INTO users (id, username, display_name) VALUES (1, 'u', 'U')`)
	exec(`INSERT INTO items (id, library_id, type, title, sort_title) VALUES (100, 1, 'artist', 'Artist A', 'artist a'), (101, 1, 'artist', 'Artist B', 'artist b')`)
	exec(`INSERT INTO items (id, library_id, type, parent_id, title, sort_title, year) VALUES (200, 1, 'album', 100, 'Album', 'album', 1995)`)
	exec(`INSERT INTO tags (id, kind, name) VALUES (1, 'genre', 'House')`)
	exec(`INSERT INTO item_tags (item_id, tag_id) VALUES (200, 1)`)
	for i := 1; i <= 7; i++ {
		artist, lib := 100, 1
		if i%2 == 0 {
			artist = 101
		}
		if i == 6 {
			lib = 2
		}
		exec(`INSERT INTO items (id, library_id, type, parent_id, grandparent_id, title, sort_title, duration_ms) VALUES (?, ?, 'track', 200, ?, ?, ?, 300000)`,
			i, lib, artist, fmt.Sprintf("Track %d", i), fmt.Sprintf("track %d", i))
		exec(`INSERT INTO media_versions (id, item_id) VALUES (?, ?)`, i, i)
		container, codec := "mp3", "mp3"
		if i == 7 {
			container, codec = "asf", "wmav2"
		}
		exec(`INSERT INTO media_files (id, version_id, library_id, path, size, mtime, container, audio_codec, duration_ms) VALUES (?, ?, ?, ?, 1, 1, ?, ?, 300000)`,
			i, i, lib, fmt.Sprintf("/music/%d.%s", i, container), container, codec)
	}
	return d
}

// fakeSoundprint answers /health and /dj_analyze like the sidecar: tempo 120 + the track
// number, key 8A for odd tracks and 9A for even, energy rising with the number; file 3 is
// unreadable.
func fakeSoundprint(t *testing.T) *httptest.Server {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/health":
			json.NewEncoder(w).Encode(map[string]any{"model": "m", "dj": "dj#1+ast"})
		case "/dj_analyze":
			var req struct{ Paths []string }
			json.NewDecoder(r.Body).Decode(&req)
			var results []map[string]any
			for _, p := range req.Paths {
				var n int
				fmt.Sscanf(filepath.Base(p), "%d.", &n)
				if n == 3 {
					results = append(results, map[string]any{"path": p, "error": "unreadable file"})
					continue
				}
				cam := "8A"
				if n%2 == 0 {
					cam = "9A"
				}
				results = append(results, map[string]any{"path": p, "bpm": 120 + n, "bpmConfidence": 0.9, "key": "A minor", "camelot": cam,
					"keyConfidence": 0.7, "energy": 0.5 + 0.05*float64(n), "energyCurve": []float32{0.4, 0.6, 0.8},
					"beatGrid":  map[string]any{"firstBeatMs": 10, "firstDownbeatMs": 10, "beatsPerBar": 4, "segments": []any{map[string]any{"startMs": 10, "bpm": 120 + n}}},
					"sections":  []any{map[string]any{"startMs": 0, "endMs": 30000, "kind": "intro", "bars": 16}, map[string]any{"startMs": 30000, "endMs": 300000, "kind": "body", "bars": 140}},
					"vocals":    []any{map[string]any{"startMs": 60000, "endMs": 90000}},
					"cuePoints": []any{map[string]any{"ms": 10, "kind": "mix_in"}, map[string]any{"ms": 270000, "kind": "mix_out"}}})
			}
			json.NewEncoder(w).Encode(map[string]any{"model": "dj#1+ast", "results": results})
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)
	return srv
}

func TestAnalyzeListDetailAndCues(t *testing.T) {
	ctx := context.Background()
	d := library(t)
	srv := fakeSoundprint(t)
	enabled := false
	s := &Service{DB: d, Client: &soundprint.Client{BaseURL: srv.URL}, Enabled: func() bool { return enabled }}

	if msg, _ := s.Analyze(ctx); msg != "DJ analysis is turned off" {
		t.Fatalf("off: %q", msg)
	}
	enabled = true
	msg, err := s.Analyze(ctx)
	if err != nil || !strings.HasPrefix(msg, "Analysed 6 tracks") || !strings.Contains(msg, "(1 unreadable)") {
		t.Fatalf("analyze: %q %v", msg, err)
	}
	if msg, _ := s.Analyze(ctx); msg != "All 6 tracks analysed" {
		t.Fatalf("second run: %q", msg)
	}
	st := s.Status(ctx)
	if !st.Enabled || !st.SoundprintAvailable || st.Analyzed != 6 || st.Failed != 1 || st.Total != 7 || st.Unsupported != 1 {
		t.Fatalf("status %+v", st)
	}

	// The list: library restrictions apply; the WMA track is listed, flagged.
	all, total, err := s.List(ctx, Query{Access: items.Unrestricted, Sort: "bpm"})
	if err != nil || total != 7 {
		t.Fatalf("list %d %v", total, err)
	}
	if all[0].ID != 1 || *all[0].BPM != 121 || all[0].Camelot != "8A" || all[0].Analysis != "ready" || all[0].Genres[0] != "House" || all[0].Year != 1995 {
		t.Fatalf("first %+v", all[0])
	}
	var wma Track
	for _, tr := range all {
		if tr.ID == 7 {
			wma = tr
		}
		if tr.ID == 3 && tr.Analysis != "failed" {
			t.Errorf("track 3 should have failed: %s", tr.Analysis)
		}
	}
	if wma.Playable() || wma.Format() != "WMA" {
		t.Errorf("wma %+v", wma)
	}
	no := false
	if _, n, _ := s.List(ctx, Query{Access: items.Unrestricted, Playable: &no}); n != 1 {
		t.Errorf("unsupported filter: %d", n)
	}
	if _, n, _ := s.List(ctx, Query{Access: items.Access{LibraryIDs: []int64{1}}}); n != 6 {
		t.Errorf("restricted: %d", n)
	}
	if _, n, _ := s.List(ctx, Query{Access: items.Unrestricted, BPMMin: 123, BPMMax: 125}); n != 2 {
		t.Errorf("bpm filter: %d", n) // 4 and 5 (3 failed, no Soundprint estimate)
	}
	if _, n, _ := s.List(ctx, Query{Access: items.Unrestricted, Camelot: []string{"9a"}}); n != 3 {
		t.Errorf("camelot filter: %d", n)
	}
	if _, n, _ := s.List(ctx, Query{Access: items.Unrestricted, Text: "track 2"}); n != 1 {
		t.Errorf("text filter: %d", n)
	}
	if _, err := s.Get(ctx, items.Access{LibraryIDs: []int64{1}}, 6); err != ErrNotFound {
		t.Errorf("hidden track: %v", err)
	}

	det, err := s.Detail(ctx, items.Unrestricted, 1, 2)
	if err != nil || det.BeatGrid == nil || det.BeatGrid.FirstDownbeatMs != 10 || len(det.Sections) != 2 || len(det.EnergyCurve) != 3 || det.Cues != nil {
		t.Fatalf("detail %+v %v", det, err)
	}

	// Cues: saved, validated, and flagged when the file changes.
	if _, err := s.SaveCues(ctx, 1, det.Track, Cues{Cues: []Cue{{Slot: 1, Ms: 10, Kind: "hot"}, {Slot: 1, Ms: 20, Kind: "hot"}}}); err == nil {
		t.Error("duplicate slot accepted")
	}
	if _, err := s.SaveCues(ctx, 1, det.Track, Cues{Cues: []Cue{{Slot: 1, Ms: 10, Kind: "hot"}, {Slot: 2, Ms: 5000, Kind: "loop", LengthBeats: 8}}, GridOffsetMs: 4}); err != nil {
		t.Fatal(err)
	}
	c, _ := s.UserCues(ctx, 1, 2)
	if c == nil || len(c.Cues) != 2 || c.GridOffsetMs != 4 || c.FileChanged {
		t.Fatalf("cues %+v", c)
	}
	if c.GridBPM != nil || c.GridDownbeatMs != nil {
		t.Errorf("no tempo correction was saved: %+v", c)
	}
	// A tempo and downbeat from track prep come back as saved; a tempo out of range is refused.
	bpm, down := 124.5, 1830.0
	if _, err := s.SaveCues(ctx, 1, det.Track, Cues{GridBPM: &bpm, GridDownbeatMs: &down}); err != nil {
		t.Fatal(err)
	}
	if c, _ := s.UserCues(ctx, 1, 2); c == nil || c.GridBPM == nil || *c.GridBPM != bpm || c.GridDownbeatMs == nil || *c.GridDownbeatMs != down || len(c.Cues) != 0 {
		t.Fatalf("grid correction %+v", c)
	}
	tooFast := 400.0
	if _, err := s.SaveCues(ctx, 1, det.Track, Cues{GridBPM: &tooFast}); err == nil {
		t.Error("tempo of 400 accepted")
	}
	d.Exec(`UPDATE dj_user_cues SET file_id = 999`)
	if c, _ := s.UserCues(ctx, 1, 2); !c.FileChanged {
		t.Error("file change not flagged")
	}

	// Deleting the analysis keeps people's cues.
	if err := s.DeleteAnalysis(ctx); err != nil {
		t.Fatal(err)
	}
	if c, _ := s.UserCues(ctx, 1, 2); c == nil {
		t.Error("cues went with the analysis")
	}
	s.DeleteCues(ctx)
	if c, _ := s.UserCues(ctx, 1, 2); c != nil {
		t.Error("cues not deleted")
	}
}

func TestSuggest(t *testing.T) {
	ctx := context.Background()
	d := library(t)
	srv := fakeSoundprint(t)
	s := &Service{DB: d, Client: &soundprint.Client{BaseURL: srv.URL}, Enabled: func() bool { return true }}
	if _, err := s.Analyze(ctx); err != nil {
		t.Fatal(err)
	}
	// After track 1 (121 BPM, 8A, artist A): 2 and 4 are by B in 9A (in key); 5 is by A (the
	// same artist, pushed down); 3 failed; 6 is hidden; 7 is WMA.
	got, err := s.Suggest(ctx, SuggestRequest{Access: items.Access{LibraryIDs: []int64{1}}, Current: 1, Set: []int64{1}, Count: 10})
	if err != nil {
		t.Fatal(err)
	}
	ids := []int64{}
	for _, g := range got {
		ids = append(ids, g.Track.ID)
		if g.Track.ID == 6 || g.Track.ID == 7 || g.Track.ID == 3 || g.Track.ID == 1 {
			t.Errorf("suggested %d", g.Track.ID)
		}
	}
	if len(ids) < 2 || ids[0] != 2 {
		t.Fatalf("order %v", ids)
	}
	if ids[len(ids)-1] != 5 {
		t.Errorf("the same artist should come last: %v", ids)
	}
	joined := strings.Join(got[0].Reasons, ", ")
	if !strings.Contains(joined, "In key (9A)") || !strings.Contains(joined, "+1% tempo") {
		t.Errorf("reasons %q", joined)
	}
	// Strict keys leave out 10A-style clashes; banned tracks go.
	got, _ = s.Suggest(ctx, SuggestRequest{Access: items.Unrestricted, Current: 1, Banned: []int64{2}, Count: 10, Goal: Goal{KeyChanges: "strict"}})
	for _, g := range got {
		if g.Track.ID == 2 {
			t.Error("banned track suggested")
		}
	}
}

// Soundprint's estimates (from an excerpt) run higher than the DJ analysis's whole-track
// energies; each is placed among its own kind, so an unanalysed track isn't shown as intense
// just because its estimate is measured differently.
func TestEnergyLevelsBySource(t *testing.T) {
	ctx := context.Background()
	d := library(t)
	s := &Service{DB: d, Enabled: func() bool { return true }}
	for i := 1; i <= 6; i++ {
		// Estimates 0.70–0.95; DJ energies 0.20–0.45 for tracks 1–3.
		if _, err := d.Exec(`INSERT INTO soundprint (item_id, file_id, model, bpm, musical_key, mode, energy) VALUES (?, ?, 'm', 120, 'A', 'minor', ?)`,
			i, i, 0.65+0.05*float64(i)); err != nil {
			t.Fatal(err)
		}
		if i <= 3 {
			if _, err := d.Exec(`INSERT INTO dj_analysis (item_id, file_id, version, bpm, energy) VALUES (?, ?, 'v', 120, ?)`, i, i, 0.15+0.1*float64(i)); err != nil {
				t.Fatal(err)
			}
		}
	}
	tr, err := s.Get(ctx, items.Unrestricted, 4)
	if err != nil {
		t.Fatal(err)
	}
	if !tr.Estimated || tr.Energy == nil || *tr.Energy > 0.7 || *tr.Energy < 0.5 {
		t.Fatalf("track 4's estimate should sit in the middle of the estimates, got %v (estimated %v)", tr.Energy, tr.Estimated)
	}
	tr, _ = s.Get(ctx, items.Unrestricted, 3)
	if tr.Estimated || tr.Energy == nil || *tr.Energy != 1 {
		t.Fatalf("track 3 has the highest DJ energy, got %v", tr.Energy)
	}
	// A level range picks each kind by its own scale: the top third.
	list, _, err := s.List(ctx, Query{Access: items.Unrestricted, EnergyMin: 0.67, Sort: "energy", Desc: true, Limit: 10})
	if err != nil {
		t.Fatal(err)
	}
	var ids []int64
	for _, x := range list {
		ids = append(ids, x.ID)
	}
	if !slices.Contains(ids, 3) || slices.Contains(ids, 1) || slices.Contains(ids, 4) {
		t.Fatalf("energy ≥ 0.67 should hold track 3 and the top estimates, not tracks 1 or 4: %v", ids)
	}
}

func TestGenreFamilies(t *testing.T) {
	for tag, want := range map[string][]string{
		"Deep House": {"electronic"}, "Synthpop": {"electronic", "pop"}, "Drum & Bass": {"electronic"},
		"Indie Rock": {"rock"}, "Hip-Hop": {"hiphop"}, "Dancehall": {"reggae"}, "Dubstep": {"electronic"},
		"Neo-Soul": {"rnb"}, "Polka": nil,
	} {
		if got := Families(tag); !slices.Equal(got, want) {
			t.Errorf("%s: %v, want %v", tag, got, want)
		}
	}
	if got := planFamilies([]string{"Electronic", "R&B", "nonsense", "electronic", "Hip-hop"}); !slices.Equal(got, []string{"electronic", "rnb", "hiphop"}) {
		t.Errorf("planFamilies %v", got)
	}
}

func TestSuggestByGenre(t *testing.T) {
	ctx := context.Background()
	d := library(t)
	srv := fakeSoundprint(t)
	s := &Service{DB: d, Client: &soundprint.Client{BaseURL: srv.URL}, Enabled: func() bool { return true }}
	if _, err := s.Analyze(ctx); err != nil {
		t.Fatal(err)
	}
	// Tracks 1, 2 and 5 are house; 4 (artist B, in key) is rock (the album's House tag goes).
	for _, q := range []string{`DELETE FROM item_tags`, `INSERT INTO tags (id, kind, name) VALUES (2, 'genre', 'Deep House'), (3, 'genre', 'Indie Rock')`,
		`INSERT INTO item_tags (item_id, tag_id) VALUES (1, 2), (2, 2), (5, 2), (4, 3)`} {
		if _, err := d.Exec(q); err != nil {
			t.Fatal(q, err)
		}
	}
	ids := func(g Goal) []int64 {
		got, err := s.Suggest(ctx, SuggestRequest{Access: items.Access{LibraryIDs: []int64{1}}, Current: 1, Set: []int64{1}, Count: 10, Goal: g})
		if err != nil {
			t.Fatal(err)
		}
		var out []int64
		for _, x := range got {
			out = append(out, x.Track.ID)
		}
		return out
	}
	if got := ids(Goal{Families: []string{"electronic"}, GenresOnly: true}); slices.Contains(got, 4) || !slices.Contains(got, 2) {
		t.Errorf("electronic only: %v", got)
	}
	if got := ids(Goal{Families: []string{"rock"}, GenresOnly: true}); !slices.Equal(got, []int64{4}) {
		t.Errorf("rock only: %v", got)
	}
	// Preferred: rock comes first (without a goal 2 does), the rest stay.
	if got := ids(Goal{Families: []string{"rock"}}); len(got) < 2 || got[0] != 4 {
		t.Errorf("rock preferred: %v", got)
	}
	fams, genres, err := s.Genres(ctx, items.Access{LibraryIDs: []int64{1}})
	if err != nil {
		t.Fatal(err)
	}
	if len(fams) != 2 || fams[0].ID != "electronic" || fams[0].Tracks != 3 || fams[1].ID != "rock" || fams[1].Tracks != 1 {
		t.Errorf("families %+v", fams)
	}
	if len(genres) != 2 || genres[0].Name != "Deep House" || genres[0].Tracks != 3 {
		t.Errorf("genres %+v", genres)
	}
}

// A 4-minute track at 120 BPM (2-second bars) whose last 20 seconds are a near-silent tail:
// the crossfade begins on a bar line about 6 seconds before the sound ends, and the track
// starts at its first bar with sound.
func TestMixPoints(t *testing.T) {
	curve := make([]float32, 120)
	for i := range curve {
		curve[i] = 0.6
	}
	for i := 110; i < 120; i++ {
		curve[i] = 0.02
	}
	g := BeatGrid{FirstDownbeatMs: 500, BeatsPerBar: 4}
	p, ok := mixPoints(240500, 120, g, curve, []Point{{Ms: 4500, Kind: "mix_in"}, {Ms: 200000, Kind: "mix_out"}}, 6)
	if !ok {
		t.Fatal("no points")
	}
	if p.StartMs != 4500 || p.EndMs != 220500 {
		t.Errorf("start %d end %d", p.StartMs, p.EndMs)
	}
	if p.MixOutMs != 214500 || (p.MixOutMs-500)%2000 != 0 {
		t.Errorf("mix out %d", p.MixOutMs)
	}
	// Silence is cut by 30 seconds at most; a short track gets none.
	for i := 60; i < 120; i++ {
		curve[i] = 0
	}
	if p, _ := mixPoints(240500, 120, g, curve, nil, 6); p.EndMs != 210500 || p.StartMs != 0 {
		t.Errorf("long silence: %+v", p)
	}
	if _, ok := mixPoints(20000, 120, g, curve[:10], nil, 6); ok {
		t.Error("points for a 20-second track")
	}
}

// With a sidecar that has workers, tracks go to it several requests at once, and every track
// is analysed (once).
func TestAnalyzeInParallel(t *testing.T) {
	ctx := context.Background()
	d := library(t)
	for i := 8; i <= 60; i++ {
		for _, q := range []string{
			fmt.Sprintf(`INSERT INTO items (id, library_id, type, parent_id, grandparent_id, title, sort_title, duration_ms) VALUES (%d, 1, 'track', 200, 100, 'T%d', 't%d', 300000)`, i, i, i),
			fmt.Sprintf(`INSERT INTO media_versions (id, item_id) VALUES (%d, %d)`, i, i),
			fmt.Sprintf(`INSERT INTO media_files (id, version_id, library_id, path, size, mtime, container, audio_codec, duration_ms) VALUES (%d, %d, 1, '/music/%d.mp3', 1, 1, 'mp3', 'mp3', 300000)`, i, i, i),
		} {
			if _, err := d.Exec(q); err != nil {
				t.Fatal(q, err)
			}
		}
	}
	var mu sync.Mutex
	now, most, seen := 0, 0, map[string]int{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/health" {
			json.NewEncoder(w).Encode(map[string]any{"model": "m", "dj": "dj#1+ast", "djWorkers": 8})
			return
		}
		var req struct{ Paths []string }
		json.NewDecoder(r.Body).Decode(&req)
		mu.Lock()
		now++
		most = max(most, now)
		for _, p := range req.Paths {
			seen[p]++
		}
		mu.Unlock()
		time.Sleep(30 * time.Millisecond)
		mu.Lock()
		now--
		mu.Unlock()
		var results []map[string]any
		for _, p := range req.Paths {
			results = append(results, map[string]any{"path": p, "bpm": 124, "key": "A minor", "camelot": "8A",
				"beatGrid": map[string]any{"firstDownbeatMs": 0, "beatsPerBar": 4}})
		}
		json.NewEncoder(w).Encode(map[string]any{"model": "dj#1+ast", "results": results})
	}))
	t.Cleanup(srv.Close)
	s := &Service{DB: d, Client: &soundprint.Client{BaseURL: srv.URL}, Enabled: func() bool { return true }}
	msg, err := s.Analyze(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if most < 2 {
		t.Errorf("at most %d requests at once; want several", most)
	}
	for p, n := range seen {
		if n != 1 {
			t.Errorf("%s analysed %d times", p, n)
		}
	}
	var stored int
	d.QueryRow(`SELECT COUNT(*) FROM dj_analysis WHERE error IS NULL`).Scan(&stored)
	if stored != len(seen) || len(seen) < 55 {
		t.Errorf("%d stored of %d sent (%s)", stored, len(seen), msg)
	}
}

// Track 1 (8A) played three semitones up is heard in 5A: under strict keys nothing in the
// library mixes, unless tracks may be shifted a semitone: the 9A ones then do, a semitone up
// (4A), and say so.
func TestSuggestWithKeyShift(t *testing.T) {
	ctx := context.Background()
	d := library(t)
	srv := fakeSoundprint(t)
	s := &Service{DB: d, Client: &soundprint.Client{BaseURL: srv.URL}, Enabled: func() bool { return true }}
	if _, err := s.Analyze(ctx); err != nil {
		t.Fatal(err)
	}
	if got := shiftCamelot("8A", 3); got != "5A" {
		t.Fatalf("8A +3 = %s", got)
	}
	if got := shiftCamelot("9A", 1); got != "4A" {
		t.Fatalf("9A +1 = %s", got)
	}
	if got := shiftCamelot("1B", -1); got != "6B" {
		t.Fatalf("1B −1 = %s", got)
	}
	req := SuggestRequest{Access: items.Unrestricted, Current: 1, Set: []int64{1}, CurrentShift: 3, Count: 10, Goal: Goal{KeyChanges: "strict"}}
	if got, _ := s.Suggest(ctx, req); len(got) != 0 {
		t.Errorf("without key shift: %d suggestions", len(got))
	}
	req.KeyShift = true
	got, err := s.Suggest(ctx, req)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) == 0 {
		t.Fatal("nothing suggested with key shift")
	}
	for _, g := range got {
		if g.Track.ID%2 != 0 || g.KeyShift != 1 {
			t.Errorf("track %d, shift %d", g.Track.ID, g.KeyShift)
		}
		if !strings.Contains(strings.Join(g.Reasons, ", "), "In key a semitone up (4A)") {
			t.Errorf("reasons %q", g.Reasons)
		}
	}
}

// A worker crash in Soundprint isn't the file's fault: such tracks aren't stored as failed, and
// ones stored that way before (every track after a crash, on DingDong) are analysed again.
func TestSoundprintTroubleIsRetried(t *testing.T) {
	ctx := context.Background()
	d := library(t)
	if _, err := d.Exec(`INSERT INTO dj_analysis (item_id, file_id, version, error) VALUES (2, 2, 'dj#1+ast', 'A child process terminated abruptly, the process pool is not usable anymore'),
		(6, 6, 'dj#1+ast', 'the analysis crashed on this file')`); err != nil {
		t.Fatal(err)
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/health" {
			json.NewEncoder(w).Encode(map[string]any{"model": "m", "dj": "dj#1+ast"})
			return
		}
		var req struct{ Paths []string }
		json.NewDecoder(r.Body).Decode(&req)
		var results []map[string]any
		for _, p := range req.Paths {
			switch filepath.Base(p) {
			case "3.mp3":
				results = append(results, map[string]any{"path": p, "error": "unreadable file"})
			case "4.mp3":
				results = append(results, map[string]any{"path": p, "error": "the analysis crashed; try again later", "retry": true})
			case "5.mp3": // an older Soundprint, which doesn't say retry
				results = append(results, map[string]any{"path": p, "error": "A process in the process pool was terminated abruptly while the future was running or pending."})
			default:
				results = append(results, map[string]any{"path": p, "bpm": 124, "key": "A minor", "camelot": "8A",
					"beatGrid": map[string]any{"firstDownbeatMs": 0, "beatsPerBar": 4}})
			}
		}
		json.NewEncoder(w).Encode(map[string]any{"model": "dj#1+ast", "results": results})
	}))
	t.Cleanup(srv.Close)
	s := &Service{DB: d, Client: &soundprint.Client{BaseURL: srv.URL}, Enabled: func() bool { return true }}
	if st := s.Status(ctx); st.Failed != 0 {
		t.Errorf("a crash counted as %d failed tracks", st.Failed)
	}
	msg, err := s.Analyze(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(msg, "2 left for the next run") {
		t.Errorf("message %q", msg)
	}
	var ok2, rows45 int
	d.QueryRow(`SELECT COUNT(*) FROM dj_analysis WHERE item_id IN (2, 6) AND error IS NULL AND bpm = 124`).Scan(&ok2)
	d.QueryRow(`SELECT COUNT(*) FROM dj_analysis WHERE item_id IN (4, 5)`).Scan(&rows45)
	if ok2 != 2 || rows45 != 0 {
		t.Errorf("track 2 analysed again: %d; rows kept for 4 and 5: %d", ok2, rows45)
	}
	if st := s.Status(ctx); st.Failed != 1 {
		t.Errorf("%d failed; want 1 (the unreadable file)", st.Failed)
	}
	todo, _ := s.pendingTracks(ctx, "dj#1+ast", nil)
	if len(todo) != 2 {
		t.Errorf("%d tracks left; want tracks 4 and 5", len(todo))
	}
}
