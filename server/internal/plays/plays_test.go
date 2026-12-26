package plays

import (
	"context"
	"database/sql"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"marquee/internal/db"
)

func open(t *testing.T) (*sql.DB, func(q string, args ...any)) {
	t.Helper()
	d, err := db.Open(context.Background(), filepath.Join(t.TempDir(), "m.db"), t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { d.Close() })
	exec := func(q string, args ...any) {
		t.Helper()
		if _, err := d.Exec(q, args...); err != nil {
			t.Fatalf("%s: %v", q, err)
		}
	}
	exec(`INSERT INTO users (id, username, display_name) VALUES (1, 'ann', 'Ann'), (2, 'bo', 'Bo')`)
	exec(`INSERT INTO libraries (id, name, type) VALUES (1, 'Films', 'movies')`)
	exec(`INSERT INTO items (id, library_id, type, title, sort_title, duration_ms, extra_type) VALUES
		(10, 1, 'movie', 'Heat', 'heat', 100000, NULL), (11, 1, 'movie', 'Trailer', 'trailer', 100000, 'trailer'), (22, 1, 'track', 'Song', 'song', 100000, NULL)`)
	return d, exec
}

func TestContinues(t *testing.T) {
	d, exec := open(t)
	ctx := context.Background()
	now := time.Now()
	check := func(what string, user, item int64, atEnd bool, wantKey int64, wantFinished bool) {
		t.Helper()
		key, fin, err := Continues(ctx, d, user, item, now, atEnd)
		if err != nil || key != wantKey || fin != wantFinished {
			t.Errorf("%s: %d %v %v, want %d %v", what, key, fin, err, wantKey, wantFinished)
		}
	}
	check("never played", 1, 10, false, 0, false)
	exec(`INSERT INTO play_history (id, user_id, item_id, item_title, started_at) VALUES
		(1, 1, 10, 'Heat', '2026-01-01T10:00:00.000Z'), (2, 1, 22, 'Song', '2026-01-01T10:00:00.000Z'), (3, 1, 11, 'Trailer', '2026-01-01T10:00:00.000Z')`)
	check("unfinished", 1, 10, false, 1, false)
	check("someone else", 2, 10, false, 0, false)
	check("music", 1, 22, false, 0, false)
	check("an extra", 1, 11, false, 0, false)
	if key, _, _ := Continues(ctx, d, 1, 10, time.Date(2025, 12, 1, 0, 0, 0, 0, time.UTC), false); key != 0 {
		t.Errorf("before it was played: %d", key)
	}
	exec(`INSERT INTO play_history (id, user_id, item_id, item_title, started_at, play_id) VALUES (4, 1, 10, 'Heat', '2026-01-02T10:00:00.000Z', 1)`)
	check("carried on twice", 1, 10, false, 1, false)
	// Finished in the first session (another device), the second one still open.
	exec(`UPDATE play_history SET finished = 1 WHERE id = 1`)
	check("finished", 1, 10, false, 0, false)
	check("its credits", 1, 10, true, 1, true)
	// The next play, marked watched by hand.
	exec(`INSERT INTO play_history (id, user_id, item_id, item_title, started_at) VALUES (5, 1, 10, 'Heat', '2026-01-03T10:00:00.000Z')`)
	check("the next play", 1, 10, false, 5, false)
	if err := Finish(ctx, d, 1, 10); err != nil {
		t.Fatal(err)
	}
	check("marked watched", 1, 10, false, 0, false)
}

// The history from before plays were joined up.
func TestMigrateHistory(t *testing.T) {
	d, exec := open(t)
	raw, err := os.ReadFile("../db/migrations/00078_plays.sql")
	if err != nil {
		t.Fatal(err)
	}
	up, down, _ := strings.Cut(string(raw), "-- +goose Down")
	exec(down)
	exec(`INSERT INTO play_history (id, user_id, item_id, item_title, started_at, position_ms, source) VALUES
		(1, 1, 10, 'Heat', '2026-01-01T10:00:00.000Z', 20000, 'marquee'),
		(2, 1, 10, 'Heat', '2026-01-02T10:00:00.000Z', 95000, 'marquee'),
		(3, 1, 10, 'Heat', '2026-01-03T10:00:00.000Z', 0, 'marquee'),
		(4, 2, 10, 'Heat', '2026-01-03T11:00:00.000Z', 0, 'marquee'),
		(5, 1, 10, 'Heat', '2026-01-04T10:00:00.000Z', NULL, 'plex'),
		(6, 1, 10, 'Heat', '2026-01-05T10:00:00.000Z', NULL, 'plex'),
		(7, 1, 22, 'Song', '2026-01-05T10:00:00.000Z', 10, 'marquee'),
		(8, 1, 22, 'Song', '2026-01-05T11:00:00.000Z', 10, 'marquee'),
		(9, NULL, 10, 'Heat', '2026-01-05T11:00:00.000Z', 10, 'marquee'),
		(10, 1, 11, 'Trailer', '2026-01-05T11:00:00.000Z', 10, 'marquee'),
		(11, 1, 11, 'Trailer', '2026-01-05T12:00:00.000Z', 10, 'marquee')`)
	exec(`INSERT INTO playback_errors (item_id, message) VALUES (10, 'transcode: decode failed'),
		(22, 'Music: slow connection; lighter quality from here [buffered 0–31 s; in the background]')`)
	exec(up)
	want := map[int64]int64{1: 1, 2: 1, 3: 3, 4: 4, 5: 3, 6: 6, 7: 7, 8: 8, 9: 9, 10: 10, 11: 11}
	rows, err := d.Query(`SELECT h.id, ` + Key + ` FROM play_history h`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	for rows.Next() {
		var id, key int64
		if err := rows.Scan(&id, &key); err != nil {
			t.Fatal(err)
		}
		if key != want[id] {
			t.Errorf("row %d: play %d, want %d", id, key, want[id])
		}
		delete(want, id)
	}
	if len(want) != 0 {
		t.Errorf("rows missing: %v", want)
	}
	var left int
	d.QueryRow(`SELECT COUNT(*) FROM playback_errors`).Scan(&left)
	if left != 1 {
		t.Errorf("%d playback errors left, want the real one", left)
	}
}
