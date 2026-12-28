package metadata

import (
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"testing"

	"marquee/internal/db"
	"marquee/internal/settings"
)

// A title OMDb answers with an error for is asked for again after a day, not with every scan;
// when OMDb itself is unreachable or broken, the next scan asks again.
func TestRatingsRetry(t *testing.T) {
	dir, ctx := t.TempDir(), context.Background()
	d, err := db.Open(ctx, filepath.Join(dir, "t.db"), dir)
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	store, _ := settings.Open(ctx, d)
	store.Update(ctx, func(s *settings.Settings) error { s.Metadata.OMDbAPIKey = "k"; return nil })
	mustExec(t, d, `INSERT INTO libraries(id, name, type) VALUES (1, 'Movies', 'movies')`)
	mustExec(t, d, `INSERT INTO items(id, library_id, type, title, sort_title) VALUES (10, 1, 'movie', 'New', 'New')`)
	mustExec(t, d, `INSERT INTO external_ids(item_id, provider, value) VALUES (10, 'imdb', 'tt1')`)

	asked, answer := 0, `<html>bad gateway</html>`
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		asked++
		io.WriteString(w, answer)
	}))
	defer srv.Close()
	svc := &Service{DB: d, Settings: store, omdbURL: srv.URL + "/"}
	refresh := func(want int, what string) {
		t.Helper()
		asked = 0
		if err := svc.RefreshRatings(ctx, 1); err != nil {
			t.Fatal(err)
		}
		if asked != want {
			t.Errorf("%s: asked %d times, want %d", what, asked, want)
		}
	}
	refresh(1, "OMDb broken")
	answer = `{"Response":"False","Error":"Error getting data."}`
	refresh(1, "after OMDb was broken")
	refresh(0, "straight after the title's error")
	// 23 hours later, then 25.
	mustExec(t, d, `UPDATE items SET ratings_refreshed_at = strftime('%Y-%m-%dT%H:%M:%fZ', ratings_refreshed_at, '-23 hours')`)
	refresh(0, "23 hours later")
	mustExec(t, d, `UPDATE items SET ratings_refreshed_at = strftime('%Y-%m-%dT%H:%M:%fZ', ratings_refreshed_at, '-2 hours')`)
	answer = `{"Response":"True","imdbRating":"7.5"}`
	refresh(1, "a day later")
	var rating float64
	d.QueryRow(`SELECT imdb_rating FROM items WHERE id = 10`).Scan(&rating)
	if rating != 7.5 {
		t.Errorf("rating = %v", rating)
	}
	refresh(0, "with a rating")
}
