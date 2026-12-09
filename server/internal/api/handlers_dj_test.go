package api

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"

	"marquee/internal/auth"
	"marquee/internal/db"
	"marquee/internal/dj"
	"marquee/internal/items"
	"marquee/internal/netclass"
	"marquee/internal/settings"
)

// The DJ endpoints' gate (DJ-1): off by default; admins always, kids never, others with
// canUseDJ; away from home only when the account may stream remotely. The audio route serves
// the original file byte for byte and refuses formats the app can't play (no conversion).
func TestDJGateAndAudio(t *testing.T) {
	ctx := context.Background()
	dir := t.TempDir()
	d, err := db.Open(ctx, filepath.Join(dir, "t.db"), dir)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { d.Close() })
	store, err := settings.Open(ctx, d)
	if err != nil {
		t.Fatal(err)
	}
	song := filepath.Join(dir, "song.mp3")
	os.WriteFile(song, []byte("ID3 original bytes"), 0o644)
	for _, q := range []string{
		`INSERT INTO libraries(id, name, type, sort_order) VALUES (1, 'Music', 'music', 0)`,
		`INSERT INTO items(id, library_id, type, title, sort_title) VALUES (1, 1, 'track', 'Song', 'song'), (2, 1, 'track', 'Old', 'old')`,
		`INSERT INTO media_versions(id, item_id) VALUES (1, 1), (2, 2)`,
		`INSERT INTO media_files(id, version_id, library_id, path, size, mtime, container, audio_codec) VALUES
			(1, 1, 1, '` + song + `', 18, 1, 'mp3', 'mp3'), (2, 2, 1, '/x/old.wma', 1, 1, 'asf', 'wmav2')`,
	} {
		if _, err := d.Exec(q); err != nil {
			t.Fatal(q, err)
		}
	}
	a := auth.NewService(d)
	mk := func(name string, admin bool, r auth.Restrictions) context.Context {
		u, err := a.Create(ctx, auth.NewUser{Username: name, Password: "a long test password", IsAdmin: admin, IsManaged: r.IsKid, Restrictions: r})
		if err != nil {
			t.Fatal(err)
		}
		return auth.WithSession(ctx, auth.Session{User: u})
	}
	no := false
	admin := mk("admin", true, auth.Restrictions{})
	plain := mk("plain", false, auth.Restrictions{})
	allowed := mk("dj", false, auth.Restrictions{UseDJ: true})
	kid := mk("kid", false, auth.Restrictions{UseDJ: true, IsKid: true})
	homeOnly := mk("home", false, auth.Restrictions{UseDJ: true, AllowRemote: &no})
	h := &Handlers{DB: d, Auth: a, Settings: store, Items: items.NewStore(d), DJ: &dj.Service{DB: d, Enabled: func() bool { return store.Get().DJ.Enabled }}}

	status := func(c context.Context) DjStatus200JSONResponse {
		r, _ := h.DjStatus(c, DjStatusRequestObject{})
		return r.(DjStatus200JSONResponse)
	}
	tracks := func(c context.Context) any {
		r, _ := h.DjTracks(c, DjTracksRequestObject{})
		return r
	}
	if s := status(admin); s.Enabled || s.Error == nil || *s.Error != DjDisabled {
		t.Fatalf("off by default: %+v", s)
	}
	if _, ok := tracks(admin).(DjTracks403JSONResponse); !ok {
		t.Fatal("tracks answered while off")
	}
	store.Update(ctx, func(s *settings.Settings) error { s.DJ.Enabled = true; return nil })
	if s := status(plain); !s.Enabled || s.Allowed || *s.Error != DjNotAllowed {
		t.Fatalf("plain: %+v", s)
	}
	remote := func(c context.Context) context.Context {
		return WithRequestInfo(c, RequestInfo{Class: netclass.Remote})
	}
	for name, c := range map[string]context.Context{"admin": admin, "dj": allowed, "dj remote": remote(allowed)} {
		if r, ok := tracks(c).(DjTracks200JSONResponse); !ok || r.Total != 2 {
			t.Errorf("%s: %#v", name, tracks(c))
		}
	}
	for name, c := range map[string]context.Context{"plain": plain, "kid": kid, "home only, away": remote(homeOnly)} {
		if _, ok := tracks(c).(DjTracks403JSONResponse); !ok {
			t.Errorf("%s allowed", name)
		}
	}
	if _, ok := tracks(homeOnly).(DjTracks200JSONResponse); !ok {
		t.Error("home only, at home: refused")
	}

	// Audio: the original bytes, with Range; 415 for WMA.
	get := func(c context.Context, path, rng string) *httptest.ResponseRecorder {
		req := httptest.NewRequest("GET", path, nil).WithContext(c)
		if rng != "" {
			req.Header.Set("Range", rng)
		}
		w := httptest.NewRecorder()
		h.DJAudio().ServeHTTP(w, req)
		return w
	}
	if w := get(allowed, "/api/v1/dj/audio/1", ""); w.Code != 200 || w.Body.String() != "ID3 original bytes" || w.Header().Get("Content-Type") != "audio/mpeg" {
		t.Fatalf("audio %d %q %s", w.Code, w.Body.String(), w.Header().Get("Content-Type"))
	}
	if w := get(allowed, "/api/v1/dj/audio/1", "bytes=4-11"); w.Code != http.StatusPartialContent || w.Body.String() != "original" {
		t.Errorf("range %d %q", w.Code, w.Body.String())
	}
	if w := get(allowed, "/api/v1/dj/audio/2", ""); w.Code != http.StatusUnsupportedMediaType {
		t.Errorf("wma %d", w.Code)
	}
	if w := get(plain, "/api/v1/dj/audio/1", ""); w.Code != http.StatusForbidden {
		t.Errorf("plain audio %d", w.Code)
	}
	r, _ := h.DjTracks(allowed, DjTracksRequestObject{})
	for _, tr := range r.(DjTracks200JSONResponse).Items {
		if tr.Id == 1 && (tr.AudioUrl != "/api/v1/dj/audio/1" || !tr.Playable) || tr.Id == 2 && (tr.AudioUrl != "" || tr.Playable || tr.Format != "WMA") {
			t.Errorf("track %+v", tr)
		}
	}

	// Kids can't be given the permission through the API either.
	if !*toAPIRestrictions(auth.Restrictions{UseDJ: true}).CanUseDJ || *toAPIRestrictions(auth.Restrictions{UseDJ: true, IsKid: true}).CanUseDJ {
		t.Error("canUseDJ")
	}
}
