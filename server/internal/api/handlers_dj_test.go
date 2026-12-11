package api

import (
	"context"
	"encoding/binary"
	"math"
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

	// The DJ app's copy of the library (DJ-3): every track with a fingerprint that changes when
	// what the app keeps of it does, and stays put otherwise; refused like the list.
	versions := func() map[int64]int64 {
		r, _ := h.DjTrackVersions(allowed, DjTrackVersionsRequestObject{})
		v, ok := r.(DjTrackVersions200JSONResponse)
		if !ok || len(v.Ids) != len(v.Versions) {
			t.Fatalf("versions %#v", r)
		}
		out := map[int64]int64{}
		for i, id := range v.Ids {
			out[id] = v.Versions[i]
		}
		return out
	}
	if r, _ := h.DjTrackVersions(plain, DjTrackVersionsRequestObject{}); r == nil {
		t.Error("versions: no answer")
	} else if _, ok := r.(DjTrackVersions403JSONResponse); !ok {
		t.Errorf("versions for plain: %#v", r)
	}
	v1 := versions()
	if len(v1) != 2 || v1[1] == 0 || v1[1] == v1[2] {
		t.Fatalf("versions %v", v1)
	}
	if v := versions(); v[1] != v1[1] || v[2] != v1[2] {
		t.Errorf("versions moved with nothing changed: %v then %v", v1, v)
	}
	d.Exec(`UPDATE items SET title = 'Song (Remix)' WHERE id = 1`)
	d.Exec(`INSERT INTO items(id, library_id, type, title, sort_title) VALUES (3, 1, 'track', 'New', 'new')`)
	d.Exec(`INSERT INTO media_versions(id, item_id) VALUES (3, 3)`)
	d.Exec(`INSERT INTO media_files(id, version_id, library_id, path, size, mtime, container, audio_codec) VALUES (3, 3, 1, '/x/new.mp3', 1, 1, 'mp3', 'mp3')`)
	if v := versions(); v[1] == v1[1] || v[2] != v1[2] || v[3] == 0 || len(v) != 3 {
		t.Errorf("after a change and a new track: %v then %v", v1, v)
	}
	if r, _ := h.DjTracks(allowed, DjTracksRequestObject{}); true {
		for _, tr := range r.(DjTracks200JSONResponse).Items {
			if tr.AddedAt == nil || tr.AddedAt.IsZero() {
				t.Errorf("track %d has no addedAt", tr.Id)
			}
		}
	}

	// Kids can't be given the permission through the API either.
	if !*toAPIRestrictions(auth.Restrictions{UseDJ: true}).CanUseDJ || *toAPIRestrictions(auth.Restrictions{UseDJ: true, IsKid: true}).CanUseDJ {
		t.Error("canUseDJ")
	}
}

// Smart mixes work without the DJ app (MUSIC-9): with them on the analysis runs and players
// get mix points; with them off they get none and fade as before.
func TestSmartMixesWithoutDJ(t *testing.T) {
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
	curve := make([]byte, 4*120)
	for i := 0; i < 110; i++ {
		binary.LittleEndian.PutUint32(curve[4*i:], math.Float32bits(0.6))
	}
	for _, q := range []string{
		`INSERT INTO libraries(id, name, type, sort_order) VALUES (1, 'Music', 'music', 0)`,
		`INSERT INTO items(id, library_id, type, title, sort_title, duration_ms) VALUES (1, 1, 'track', 'Song', 'song', 240500)`,
		`INSERT INTO media_versions(id, item_id) VALUES (1, 1)`,
		`INSERT INTO media_files(id, version_id, library_id, path, size, mtime, container, audio_codec) VALUES (1, 1, 1, '/x/a.mp3', 1, 1, 'mp3', 'mp3')`,
	} {
		if _, err := d.Exec(q); err != nil {
			t.Fatal(q, err)
		}
	}
	if _, err := d.Exec(`INSERT INTO dj_analysis(item_id, file_id, version, bpm, beat_grid, energy_curve, cue_points) VALUES (1, 1, 'v', 120,
		'{"firstDownbeatMs":500,"beatsPerBar":4}', ?, '[{"ms":4500,"kind":"mix_in"}]')`, curve); err != nil {
		t.Fatal(err)
	}
	a := auth.NewService(d)
	u, err := a.Create(ctx, auth.NewUser{Username: "plain", Password: "a long test password"})
	if err != nil {
		t.Fatal(err)
	}
	c := auth.WithSession(ctx, auth.Session{User: u})
	svc := &dj.Service{DB: d, Enabled: func() bool { return store.Get().DJ.Enabled }, SmartMixes: func() bool { return store.Get().Music.SmartMixes }}
	h := &Handlers{DB: d, Auth: a, Settings: store, Items: items.NewStore(d), DJ: svc}
	points := func() []MixPoints {
		r, err := h.MusicTransitions(c, MusicTransitionsRequestObject{Body: &MusicTransitionsJSONRequestBody{Ids: []int64{1, 99}}})
		if err != nil {
			t.Fatal(err)
		}
		return r.(MusicTransitions200JSONResponse).Items
	}
	if svc.Analysing() || len(points()) != 0 {
		t.Fatal("smart mixes should be off by default")
	}
	store.Update(ctx, func(s *settings.Settings) error { s.Music.SmartMixes = true; return nil })
	if !svc.Analysing() || store.Get().DJ.Enabled {
		t.Fatal("smart mixes alone should run the analysis, with the DJ app still off")
	}
	p := points()
	if len(p) != 1 || p[0].Id != 1 || p[0].StartMs != 4500 || p[0].EndMs != 220500 || p[0].MixOutMs != 214500 {
		t.Fatalf("points %+v", p)
	}
	if r, _ := h.DjTracks(c, DjTracksRequestObject{}); r == nil {
		t.Fatal("no answer")
	} else if _, ok := r.(DjTracks403JSONResponse); !ok {
		t.Fatalf("the DJ app's endpoints should stay closed: %T", r)
	}
}
