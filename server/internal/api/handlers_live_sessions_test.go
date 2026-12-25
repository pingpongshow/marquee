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
	"marquee/internal/livetv"
	"marquee/internal/netclass"
	"marquee/internal/playback"
	"marquee/internal/settings"
	"marquee/internal/vod"
)

// The dashboard lists Live TV and films passed through from their source, with who is
// watching and where; people who aren't administrators see only their own.
func TestLiveSessions(t *testing.T) {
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
	// A channel that keeps going, at the speed it plays.
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		cmd := exec.CommandContext(r.Context(), ffmpeg, "-v", "error", "-re", "-f", "lavfi", "-i", "testsrc=size=320x240:rate=25", "-re", "-f", "lavfi", "-i", "sine=frequency=440",
			"-t", "60", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-g", "25", "-c:a", "aac", "-f", "mpegts", "pipe:1")
		cmd.Stdout = w
		cmd.Run()
	}))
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
	run := func(q string, args ...any) int64 {
		t.Helper()
		r, err := d.Exec(q, args...)
		if err != nil {
			t.Fatalf("%s: %v", q, err)
		}
		id, _ := r.LastInsertId()
		return id
	}
	channel := run(`INSERT INTO live_channels(source_id, source_key, number, name, logo_url, stream_url) VALUES ('d', 'news', '4', 'News One', 'http://logo/x.png', ?)`, srv.URL+"/in.ts")
	run(`INSERT INTO live_programmes(channel_id, start, stop, title) VALUES (?, strftime('%Y-%m-%dT%H:%M:%SZ', 'now', '-10 minutes'), strftime('%Y-%m-%dT%H:%M:%SZ', 'now', '+20 minutes'), 'Evening News')`, channel)
	film := run(`INSERT INTO vod_movies(source_id, source_key, title, stream_url, runtime_ms, added_at) VALUES ('p', 'f', 'A Film', 'x', 5000000, '2026-01-01T00:00:00Z')`)

	a := auth.NewService(d)
	person := func(name string, admin bool) (context.Context, auth.User, int64) {
		t.Helper()
		u, err := a.Create(ctx, auth.NewUser{Username: name, Password: "correct horse", IsAdmin: admin})
		if err != nil {
			t.Fatal(err)
		}
		dev := run(`INSERT INTO devices(user_id, client_id, name, platform, token_hash) VALUES (?, ?, ?, 'tvos', ?)`, u.ID, name, name+"'s TV", name)
		return auth.WithSession(ctx, auth.Session{User: u, DeviceID: dev}), u, dev
	}
	adminCtx, _, _ := person("ann", true)
	bobCtx, bob, bobTV := person("bob", false)
	catCtx, cat, _ := person("cat", false)

	live := &livetv.Service{DB: d, Settings: store, Sessions: &livetv.Sessions{FFmpeg: ffmpeg, FFprobe: ffprobe, Dir: filepath.Join(dir, "live")}}
	films := &vod.Service{DB: d, Settings: store, Streams: &vod.Streams{}}
	h := &Handlers{DB: d, Auth: a, Settings: store, LiveTV: live, VOD: films, Playback: &playback.Manager{DB: d, Settings: store}}
	h.Playback.SetOthers(func() []playback.OtherStream { return OtherStreams(live, films) })
	list := func(c context.Context) []LiveSessionInfo {
		t.Helper()
		r, err := h.ListLiveSessions(c, ListLiveSessionsRequestObject{})
		if err != nil {
			t.Fatal(err)
		}
		l, ok := r.(ListLiveSessions200JSONResponse)
		if !ok {
			t.Fatalf("list: %#v", r)
		}
		return l
	}
	if l := list(adminCtx); l == nil || len(l) != 0 {
		t.Fatalf("nothing playing: %#v", l)
	}

	ls, err := live.Sessions.Start(ctx, channel, bob.ID, srv.URL+"/in.ts", livetv.Options{VideoCodecs: []string{"h264"}, AudioCodecs: []string{"aac"},
		DeviceID: bobTV, ClientIP: "10.0.0.5", ChannelName: "News One"})
	if err != nil {
		t.Fatal(err)
	}
	l := list(adminCtx)
	if len(l) != 1 {
		t.Fatalf("live: %+v", l)
	}
	s := l[0]
	if s.Kind != LiveSessionInfoKindLive || s.Title != "News One" || len(s.Viewers) != 1 || s.Viewers[0] != bob.DisplayName ||
		nzs(s.DeviceName) != "bob's TV" || nzs(s.ClientIp) != "10.0.0.5" || nzs(s.ChannelNumber) != "4" || s.LogoUrl == nil ||
		s.Programme == nil || s.Programme.Title != "Evening News" || s.Method != LiveSessionInfoMethodCopy || s.Encoder != nil ||
		s.BitrateKbps == nil || s.State != LiveSessionInfoStatePlaying {
		t.Errorf("live: %+v", s)
	}
	if u := h.Playback.Usage(); u.Streams != 1 || u.LocalKbps == 0 || u.Transcodes != 0 {
		t.Errorf("totals: %+v", u)
	}
	if tasks := h.liveActivity(ctx, auth.Session{User: auth.User{IsAdmin: true}}); len(tasks) != 1 || tasks[0].Id != "live:"+ls.ID ||
		tasks[0].Progress.Total != 1800 || tasks[0].Progress.Done < 590 || tasks[0].Progress.Done > 660 {
		t.Errorf("activity: %+v", tasks)
	}
	if l := list(bobCtx); len(l) != 1 {
		t.Errorf("bob's own: %+v", l)
	}
	if l := list(catCtx); len(l) != 0 {
		t.Errorf("cat sees bob's: %+v", l)
	}
	// Only an administrator can end it for everyone; for others it's an ordinary goodbye.
	stop := func(c context.Context) {
		t.Helper()
		if _, err := h.StopLiveSession(c, StopLiveSessionRequestObject{SessionId: ls.ID, Params: StopLiveSessionParams{Everyone: ptr(true)}}); err != nil {
			t.Fatal(err)
		}
	}
	if stop(catCtx); live.Sessions.Get(ls.ID) == nil {
		t.Error("cat stopped bob's stream")
	}
	if stop(adminCtx); live.Sessions.Get(ls.ID) != nil {
		t.Error("the administrator's stop left it running")
	}

	// A film passed through is listed; one the server plays itself is a playback session.
	st := films.Streams.Start(cat.ID, film, "http://x/f.m3u8", "")
	st.SetViewer(vod.Viewer{Remote: true})
	films.Streams.StartPlayback(cat.ID, film, "session")
	l = list(adminCtx)
	if len(l) != 1 || l[0].Kind != LiveSessionInfoKindVod || l[0].Title != "A Film" || l[0].Viewers[0] != cat.DisplayName ||
		l[0].NetworkClass == nil || *l[0].NetworkClass != NetworkClass(netclass.Remote) || l[0].DurationMs == nil || *l[0].DurationMs != 5000000 {
		t.Errorf("film: %+v", l)
	}
	if l := list(bobCtx); len(l) != 0 {
		t.Errorf("bob sees cat's film: %+v", l)
	}
}
