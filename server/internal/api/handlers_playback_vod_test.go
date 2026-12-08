package api

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os/exec"
	"path/filepath"
	"testing"

	"marquee/internal/auth"
	"marquee/internal/db"
	"marquee/internal/items"
	"marquee/internal/playback"
	"marquee/internal/settings"
	"marquee/internal/vod"
)

// A library film with no audio in the person's language plays its copy on demand that has it
// (LIVE-6): in that language, counting for the library item. Asking for a track, a track
// remembered for the film, or a library copy in the language plays the library's.
func TestFilmPlaysCopyOnDemandInThePersonsLanguage(t *testing.T) {
	ffmpeg, err := exec.LookPath("ffmpeg")
	if err != nil {
		t.Skip("ffmpeg not installed")
	}
	ffprobe, err := exec.LookPath("ffprobe")
	if err != nil {
		t.Skip("ffprobe not installed")
	}
	ctx := context.Background()
	dir := t.TempDir()
	// The copy on demand: Japanese, then English audio.
	film := filepath.Join(dir, "film.mp4")
	if out, err := exec.Command(ffmpeg, "-v", "error", "-f", "lavfi", "-i", "testsrc=size=320x240:rate=24:duration=4",
		"-f", "lavfi", "-i", "sine=frequency=440:duration=4", "-f", "lavfi", "-i", "sine=frequency=660:duration=4",
		"-map", "0", "-map", "1", "-map", "2", "-c:v", "libx264", "-g", "24", "-c:a", "aac",
		"-metadata:s:a:0", "language=jpn", "-metadata:s:a:1", "language=eng", film).CombinedOutput(); err != nil {
		t.Fatalf("making the film: %v %s", err, out)
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { http.ServeFile(w, r, film) }))
	defer srv.Close()

	d, err := db.Open(ctx, filepath.Join(dir, "t.db"), dir)
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	store, err := settings.Open(ctx, d)
	if err != nil {
		t.Fatal(err)
	}
	store.Update(ctx, func(s *settings.Settings) error {
		s.Integrations.VODEnabled = true
		s.Integrations.VODSources = []settings.VODSource{{ID: "p", Name: "Films", URL: "http://127.0.0.1:1/films.m3u", Enabled: true}}
		return nil
	})
	exec := func(q string, args ...any) int64 {
		t.Helper()
		r, err := d.Exec(q, args...)
		if err != nil {
			t.Fatalf("%s: %v", q, err)
		}
		id, _ := r.LastInsertId()
		return id
	}
	lib := exec(`INSERT INTO libraries(name, type) VALUES ('Movies', 'movies')`)
	item := exec(`INSERT INTO items(library_id, type, title, sort_title, year) VALUES (?, 'movie', 'Howl''s Moving Castle', 'Howl', 2004)`, lib)
	exec(`INSERT INTO external_ids(item_id, provider, value) VALUES (?, 'tmdb', '4935')`, item)
	v := exec(`INSERT INTO media_versions(item_id) VALUES (?)`, item)
	f := exec(`INSERT INTO media_files(version_id, library_id, path, size, mtime, duration_ms, available) VALUES (?, ?, ?, 1, 1, 4000, 1)`,
		v, lib, film)
	exec(`INSERT INTO streams(file_id, stream_index, kind, codec, width, height) VALUES (?, 0, 'video', 'h264', 320, 240)`, f)
	jpn := exec(`INSERT INTO streams(file_id, stream_index, kind, codec, language, is_default) VALUES (?, 1, 'audio', 'aac', 'jpn', 1)`, f)
	movie := exec(`INSERT INTO vod_movies(source_id, source_key, title, stream_url, added_at, tmdb_id, match_state)
		VALUES ('p', 'h1', 'Howl''s Moving Castle', ?, '2026-01-01T00:00:00Z', 4935, 'matched')`, srv.URL+"/howl.mp4")

	a := auth.NewService(d)
	user, err := a.Create(ctx, auth.NewUser{Username: "ann", Password: "correct horse", IsAdmin: true})
	if err != nil {
		t.Fatal(err)
	}
	dev := exec(`INSERT INTO devices(user_id, client_id, name, platform, token_hash) VALUES (?, 'tv', 'TV', 'tvos', 'x')`, user.ID)
	uctx := auth.WithSession(ctx, auth.Session{User: user, DeviceID: dev})
	pm := &playback.Manager{DB: d, Settings: store, TranscodeDir: dir, FFmpeg: ffmpeg, FFprobe: ffprobe}
	h := &Handlers{DB: d, Auth: a, Settings: store, Items: items.NewStore(d), Playback: pm,
		VOD: &vod.Service{DB: d, Settings: store, Streams: &vod.Streams{}}}
	body := func() PlaybackRequest {
		return PlaybackRequest{ItemId: item, Profile: DeviceProfile{Hls: true, HlsVideoCodecs: []string{"h264"}, HlsAudioCodecs: []string{"aac"},
			VideoCodecs: []string{"h264"}, AudioCodecs: []string{"aac"}, Containers: []string{"mp4"}}}
	}
	start := func(b PlaybackRequest) PlaybackSession {
		t.Helper()
		r, err := h.StartPlayback(uctx, StartPlaybackRequestObject{Body: &b})
		if err != nil {
			t.Fatal(err)
		}
		s, ok := r.(StartPlayback200JSONResponse)
		if !ok {
			t.Fatalf("start: %#v", r)
		}
		return PlaybackSession(s)
	}

	s := start(body())
	if s.VodMovieId == nil || *s.VodMovieId != movie || s.VodAudioLanguage == nil || *s.VodAudioLanguage != "eng" || s.ItemId != item || s.FileId != nil {
		t.Fatalf("not the copy on demand in English: %+v", s)
	}
	var langs string
	d.QueryRow(`SELECT languages FROM vod_audio WHERE movie_id = ?`, movie).Scan(&langs)
	if langs != "jpn,eng" {
		t.Errorf("audio languages kept: %q", langs)
	}
	// Progress counts for the library film: watched to the end, it's played.
	if err := pm.Progress(ctx, s.Id, 0, "playing"); err != nil {
		t.Fatal(err)
	}
	if err := pm.Progress(ctx, s.Id, 3900, "playing"); err != nil {
		t.Fatal(err)
	}
	var plays int
	d.QueryRow(`SELECT play_count FROM user_item_state WHERE user_id = ? AND item_id = ?`, user.ID, item).Scan(&plays)
	if plays != 1 {
		t.Errorf("library film's plays: %d", plays)
	}
	var history int
	d.QueryRow(`SELECT COUNT(*) FROM play_history WHERE item_id = ?`, item).Scan(&history)
	if history != 1 {
		t.Errorf("history entries: %d", history)
	}
	pm.Stop(ctx, s.Id)

	// The Japanese track asked for: the library's copy.
	b := body()
	b.AudioStreamId = &jpn
	if s := start(b); s.VodMovieId != nil || s.FileId == nil || *s.FileId != f {
		t.Errorf("a track asked for played the copy on demand: %+v", s)
	} else {
		pm.Stop(ctx, s.Id)
	}
	// That choice is remembered for the film: the library's from then on.
	if s := start(body()); s.VodMovieId != nil {
		t.Errorf("a remembered track played the copy on demand: %+v", s)
	} else {
		pm.Stop(ctx, s.Id)
	}
	d.Exec(`UPDATE user_item_state SET audio_language = NULL, audio_title = NULL`)
	// A library copy with English: the library's.
	exec(`INSERT INTO streams(file_id, stream_index, kind, codec, language) VALUES (?, 2, 'audio', 'aac', 'en')`, f)
	if ps := h.vodStandIn(uctx, body(), playback.Request{UserID: user.ID, ItemID: item, StartMS: -1}); ps != nil {
		t.Errorf("the library has English, yet the copy on demand played")
	}
	// Someone who wants Japanese never gets the copy on demand.
	d.Exec(`DELETE FROM streams WHERE file_id = ? AND language = 'en'`, f)
	if ps := h.vodStandIn(uctx, body(), playback.Request{UserID: user.ID, ItemID: item, StartMS: -1, UserAudioLang: "jpn"}); ps != nil {
		t.Errorf("Japanese wanted, yet the copy on demand played")
	}
}
