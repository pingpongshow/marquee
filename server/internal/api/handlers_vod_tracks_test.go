package api

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"marquee/internal/auth"
	"marquee/internal/db"
	"marquee/internal/playback"
	"marquee/internal/settings"
	"marquee/internal/vod"
)

// Films and episodes on demand list their audio and subtitle tracks, play the ones chosen,
// and remember them for the film, or for the show's next episode (PLAY-8, LIVE-6).
func TestVodTracks(t *testing.T) {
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
	srt := filepath.Join(dir, "a.srt")
	os.WriteFile(srt, []byte("1\n00:00:01,000 --> 00:00:02,000\nhello\n\n"), 0o644)
	film := filepath.Join(dir, "film.mkv")
	if out, err := exec.Command(ffmpeg, "-v", "error", "-f", "lavfi", "-i", "testsrc=size=320x240:rate=24:duration=4",
		"-f", "lavfi", "-i", "sine=frequency=440:duration=4", "-f", "lavfi", "-i", "sine=frequency=660:duration=4", "-i", srt, "-i", srt,
		"-map", "0", "-map", "1", "-map", "2", "-map", "3", "-map", "4", "-c:v", "libx264", "-g", "24", "-c:a", "aac", "-c:s", "srt",
		"-metadata:s:a:0", "language=spa", "-metadata:s:a:1", "language=eng",
		"-metadata:s:s:0", "language=eng", "-metadata:s:s:1", "language=spa", film).CombinedOutput(); err != nil {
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
		s.Integrations.VODSources = []settings.VODSource{{ID: "xc", Name: "Films", Kind: "xtream", URL: srv.URL, Username: "u", Password: "p", Enabled: true}}
		return nil
	})
	for _, q := range []string{
		`INSERT INTO vod_movies(id, source_id, source_key, title, stream_url, added_at) VALUES (3, 'xc', 'xtream:1', 'Film', '1.mkv', '2026-01-01T00:00:00Z')`,
		`INSERT INTO vod_series(id, source_id, source_key, title, added_at) VALUES (5, 'xc', 'xtream:201', 'Kings', '2026-10-01T00:00:00Z')`,
		`INSERT INTO vod_episodes(id, series_id, source_key, season, episode, stream_url) VALUES (7, 5, 'a', 1, 1, '7.mkv'), (8, 5, 'b', 1, 2, '8.mkv')`,
	} {
		if _, err := d.Exec(q); err != nil {
			t.Fatalf("%s: %v", q, err)
		}
	}
	a := auth.NewService(d)
	user, err := a.Create(ctx, auth.NewUser{Username: "ann", Password: "correct horse", IsAdmin: true})
	if err != nil {
		t.Fatal(err)
	}
	user.Preferences.AudioLanguage = "eng"
	uctx := auth.WithSession(ctx, auth.Session{User: user})
	pm := &playback.Manager{DB: d, Settings: store, TranscodeDir: dir, FFmpeg: ffmpeg, FFprobe: ffprobe}
	h := &Handlers{DB: d, Auth: a, Settings: store, Playback: pm, VOD: &vod.Service{DB: d, Settings: store,
		Streams: &vod.Streams{OnEnd: func(s *vod.Stream) { pm.Stop(ctx, s.PlaybackID) }}}}
	check := func(what string, s VodSession, audio, subtitle int) {
		t.Helper()
		if s.AudioTracks == nil || len(*s.AudioTracks) != 2 || s.SubtitleTracks == nil || len(*s.SubtitleTracks) != 2 {
			t.Fatalf("%s: tracks %+v", what, s)
		}
		if *s.AudioIndex != audio || *s.SubtitleIndex != subtitle {
			t.Errorf("%s: audio %d subtitle %d, want %d and %d", what, *s.AudioIndex, *s.SubtitleIndex, audio, subtitle)
		}
		h.StopVodSession(uctx, StopVodSessionRequestObject{SessionId: s.Id})
	}
	movie := func(b PlayVodMovieJSONRequestBody) VodSession {
		t.Helper()
		r, err := h.PlayVodMovie(uctx, PlayVodMovieRequestObject{MovieId: 3, Body: &b})
		s, ok := r.(PlayVodMovie200JSONResponse)
		if err != nil || !ok {
			t.Fatalf("play: %v %#v", err, r)
		}
		return VodSession(s)
	}
	episode := func(id int64, b PlayVodEpisodeJSONRequestBody) VodSession {
		t.Helper()
		r, err := h.PlayVodEpisode(uctx, PlayVodEpisodeRequestObject{EpisodeId: id, Body: &b})
		s, ok := r.(PlayVodEpisode200JSONResponse)
		if err != nil || !ok {
			t.Fatalf("play: %v %#v", err, r)
		}
		return VodSession(s)
	}

	check("the person's language", movie(PlayVodMovieJSONRequestBody{}), 2, -1)
	check("chosen", movie(PlayVodMovieJSONRequestBody{AudioIndex: ptr(1), SubtitleIndex: ptr(3)}), 1, 3)
	check("remembered", movie(PlayVodMovieJSONRequestBody{}), 1, 3)
	// Subtitles switched in the player itself are remembered too, and leave the audio's choice.
	s := movie(PlayVodMovieJSONRequestBody{})
	if r, err := h.ReportVodPlayback(uctx, ReportVodPlaybackRequestObject{SessionId: s.Id,
		Body: &ReportVodPlaybackJSONRequestBody{PositionMs: 1000, SubtitleIndex: ptr(-1)}}); err != nil {
		t.Fatal(err)
	} else if _, ok := r.(ReportVodPlayback204Response); !ok {
		t.Fatalf("report: %#v", r)
	}
	h.StopVodSession(uctx, StopVodSessionRequestObject{SessionId: s.Id})
	check("turned off in the player", movie(PlayVodMovieJSONRequestBody{}), 1, -1)

	check("episode in the person's language", episode(7, PlayVodEpisodeJSONRequestBody{}), 2, -1)
	check("episode chosen", episode(7, PlayVodEpisodeJSONRequestBody{AudioIndex: ptr(1), SubtitleIndex: ptr(4)}), 1, 4)
	check("the next episode", episode(8, PlayVodEpisodeJSONRequestBody{}), 1, 4)
	check("the film keeps its own", movie(PlayVodMovieJSONRequestBody{}), 1, -1)
	if n := len(pm.List()); n != 0 {
		t.Errorf("%d sessions left", n)
	}
}
