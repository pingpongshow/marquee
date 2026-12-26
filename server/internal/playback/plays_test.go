package playback

import (
	"context"
	"path/filepath"
	"testing"

	"marquee/internal/db"
	"marquee/internal/plays"
	"marquee/internal/settings"
)

// A film paused and carried on, restarted at another quality, or opened again before its end is
// one play; starting it again after the end is another. Every song started is a play (ADM-4).
func TestResumedFilmIsOnePlay(t *testing.T) {
	dir := t.TempDir()
	ctx := context.Background()
	database, err := db.Open(ctx, filepath.Join(dir, "t.db"), filepath.Join(dir, "b"))
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()
	exec := func(q string, args ...any) int64 {
		t.Helper()
		res, err := database.Exec(q, args...)
		if err != nil {
			t.Fatal(err)
		}
		id, _ := res.LastInsertId()
		return id
	}
	user := exec(`INSERT INTO users (username, display_name) VALUES ('ann', 'Ann')`)
	exec(`INSERT INTO devices (id, user_id, client_id, name, platform, token_hash) VALUES (1, ?, 'tv', 'TV', 'tvos', 'a'), (2, ?, 'web', 'Web', 'web', 'b')`, user, user)
	lib := exec(`INSERT INTO libraries (name, type) VALUES ('Films', 'movies')`)
	add := func(typ, title string) int64 {
		item := exec(`INSERT INTO items (library_id, type, title, sort_title, duration_ms) VALUES (?, ?, ?, ?, 1000000)`, lib, typ, title, title)
		v := exec(`INSERT INTO media_versions (item_id) VALUES (?)`, item)
		f := exec(`INSERT INTO media_files (version_id, library_id, path, size, mtime, duration_ms, container, available) VALUES (?, ?, ?, 1, 1, 1000000, 'mp4', 1)`,
			v, lib, filepath.Join(dir, title+".mp4"))
		if typ == "movie" {
			exec(`INSERT INTO streams (file_id, kind, codec, stream_index, width, height) VALUES (?, 'video', 'h264', 0, 1920, 1080)`, f)
		}
		exec(`INSERT INTO streams (file_id, kind, codec, stream_index, channels) VALUES (?, 'audio', 'aac', 1, 2)`, f)
		return item
	}
	film, song := add("movie", "Film"), add("track", "Song")
	st, err := settings.Open(ctx, database)
	if err != nil {
		t.Fatal(err)
	}
	watched := 0
	m := &Manager{DB: database, Settings: st, FFmpeg: "ffmpeg", TranscodeDir: filepath.Join(dir, "transcode"),
		Events: func(kind string, _ *Session, _ int64) {
			if kind == "playback.watched" {
				watched++
			}
		}}
	play := func(item, device, from, to int64) {
		t.Helper()
		s, err := m.Start(ctx, Request{UserID: user, DeviceID: device, ItemID: item, StartMS: from, RemoteAllowed: true,
			Profile: DeviceProfile{Containers: []string{"mp4"}, VideoCodecs: []string{"h264"}, AudioCodecs: []string{"aac"}}})
		if err != nil {
			t.Fatal(err)
		}
		if err := m.Progress(ctx, s.ID, to, "playing"); err != nil {
			t.Fatal(err)
		}
		m.Stop(ctx, s.ID)
	}
	check := func(what string, item int64, wantPlays, wantCount int) {
		t.Helper()
		var n, count int
		database.QueryRow(`SELECT COUNT(DISTINCT `+plays.Key+`) FROM play_history h WHERE h.item_id = ?`, item).Scan(&n)
		database.QueryRow(`SELECT COALESCE(MAX(play_count), 0) FROM user_item_state WHERE item_id = ?`, item).Scan(&count)
		if n != wantPlays || count != wantCount {
			t.Errorf("%s: %d plays, watched %d times; want %d and %d", what, n, count, wantPlays, wantCount)
		}
	}
	play(film, 1, 0, 300000)
	play(film, 1, 300000, 500000) // later
	play(film, 2, 500000, 600000) // on another device
	check("carried on", film, 1, 0)
	play(film, 1, 600000, 950000)
	check("finished", film, 1, 1)
	play(film, 1, 950000, 960000) // another quality in the credits
	check("credits", film, 1, 1)
	if watched != 1 {
		t.Errorf("told it was watched %d times", watched)
	}
	play(film, 1, 0, 200000)
	check("again", film, 2, 1)
	play(film, 1, 200000, 990000)
	check("finished again", film, 2, 2)
	for range 3 {
		play(song, 1, 0, 20000)
	}
	check("music", song, 3, 0)
}
