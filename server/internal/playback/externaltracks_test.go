package playback

import (
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"image/png"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"marquee/internal/probe"
)

// writeSUP writes a PGS subtitle file with one white box over the bottom of a 320x180
// picture, from start to end (seconds).
func writeSUP(t *testing.T, path string, start, end float64) {
	t.Helper()
	const w, h, x, y = 200, 30, 60, 140
	var b bytes.Buffer
	seg := func(at float64, typ byte, data []byte) {
		b.WriteString("PG")
		binary.Write(&b, binary.BigEndian, uint32(at*90000))
		binary.Write(&b, binary.BigEndian, uint32(0))
		b.WriteByte(typ)
		binary.Write(&b, binary.BigEndian, uint16(len(data)))
		b.Write(data)
	}
	be := func(v ...uint16) []byte {
		var o []byte
		for _, n := range v {
			o = binary.BigEndian.AppendUint16(o, n)
		}
		return o
	}
	window := append([]byte{1, 0}, be(x, y, w, h)...)
	pcs := append(be(320, 180), 0x10, 0, 1, 0x80, 0, 0, 1)
	pcs = append(append(pcs, 0, 0, 0, 0), be(x, y)...)
	seg(start, 0x16, pcs)
	seg(start, 0x17, window)
	seg(start, 0x14, []byte{0, 0, 1, 235, 128, 128, 255}) // colour 1: opaque white
	var rle []byte
	for range h {
		rle = append(rle, 0, 0xC0|byte(w>>8), byte(w&0xff), 1, 0, 0) // a run of w pixels, end of line
	}
	n := len(rle) + 4
	ods := append([]byte{0, 0, 0, 0xC0, byte(n >> 16), byte(n >> 8), byte(n)}, be(w, h)...)
	seg(start, 0x15, append(ods, rle...))
	seg(start, 0x80, nil)
	seg(end, 0x16, append(be(320, 180), 0x10, 0, 2, 0, 0, 0, 0))
	seg(end, 0x17, window)
	seg(end, 0x80, nil)
	if err := os.WriteFile(path, b.Bytes(), 0o644); err != nil {
		t.Fatal(err)
	}
}

// trackFilm builds a minute of H.264 with Spanish and English audio, English, Spanish (ASS)
// and forced English subtitles, and image subtitles, made for a picture half the size, at
// 20-50 s. Streams 0-6.
func trackFilm(t *testing.T, ff string) string {
	t.Helper()
	dir := t.TempDir()
	srt := func(name string, every int) string {
		var b strings.Builder
		for i, n := 0, 1; i < 60; i, n = i+every, n+1 {
			fmt.Fprintf(&b, "%d\n00:00:%02d,000 --> 00:00:%02d,500\n%s at %d\n\n", n, i+1, i+3, name, i+1)
		}
		p := filepath.Join(dir, name+".srt")
		os.WriteFile(p, []byte(b.String()), 0o644)
		return p
	}
	writeSUP(t, filepath.Join(dir, "pic.sup"), 0, 30) // read from 0, moved to 20 s
	in := filepath.Join(dir, "film.mkv")
	args := []string{"-hide_banner", "-v", "error", "-f", "lavfi", "-i", "color=black:size=640x360:rate=24:duration=60",
		"-f", "lavfi", "-i", "sine=frequency=440:duration=60", "-f", "lavfi", "-i", "sine=frequency=880:duration=60",
		"-i", srt("english", 5), "-i", srt("spanish", 5), "-i", srt("forced", 50), "-itsoffset", "20", "-i", filepath.Join(dir, "pic.sup"),
		"-map", "0", "-map", "1", "-map", "2", "-map", "3", "-map", "4", "-map", "5", "-map", "6",
		"-c:v", "libx264", "-preset", "ultrafast", "-g", "48", "-c:a", "aac", "-c:s", "srt", "-c:s:1", "ass", "-c:s:3", "copy",
		"-metadata:s:a:0", "language=spa", "-metadata:s:a:1", "language=eng",
		"-metadata:s:s:0", "language=eng", "-metadata:s:s:1", "language=spa", "-metadata:s:s:2", "language=eng",
		"-metadata:s:s:3", "language=eng", "-disposition:s:2", "forced", in}
	if out, err := exec.Command(ff, args...).CombinedOutput(); err != nil {
		t.Skipf("can't build sample: %v %s", err, out)
	}
	return in
}

func TestExternalTracks(t *testing.T) {
	ff := ffmpegPath(t)
	file := trackFilm(t, ff)
	var requests atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		http.ServeFile(w, r, file)
	}))
	defer srv.Close()
	m := externalManager(t, ff)
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	h := m.StreamHandler(t.TempDir())
	start := func(r ExternalRequest) (*Session, string) {
		t.Helper()
		r.UserID, r.Title, r.URL = 1, "Film", srv.URL+"/film.mkv"
		s, err := m.StartExternal(ctx, r)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { m.Stop(context.Background(), s.ID) })
		return s, StreamPrefix + s.ID + "/"
	}

	s, base := start(ExternalRequest{AudioLang: "en", StartMS: 30_000})
	tr := s.Tracks
	if len(tr.Audio) != 2 || len(tr.Subtitles) != 4 || tr.AudioIndex != 2 || s.Media.Audio.Index != 2 {
		t.Fatalf("tracks %+v", tr)
	}
	if tr.SubtitleIndex != 5 { // English audio: only the forced subtitles
		t.Errorf("subtitle %d, want the forced track", tr.SubtitleIndex)
	}
	master := get(t, h, base+"master.m3u8").Body.String()
	if strings.Count(master, "TYPE=SUBTITLES") != 3 || !strings.Contains(master, `NAME="English (Forced)",DEFAULT=YES`) ||
		!strings.Contains(master, `LANGUAGE="spa",URI="subtitles/4.m3u8"`) || strings.Contains(master, "subtitles/6") {
		t.Errorf("master:\n%s", master)
	}
	list := get(t, h, base+"subtitles/3.m3u8").Body.String()
	if strings.Count(list, "#EXTINF") != len(s.Plan) || !strings.Contains(list, "3/0.vtt") || strings.Contains(list, "EXT-X-MAP") {
		t.Errorf("subtitle playlist:\n%s", list)
	}

	// From 30 s: the subtitles come with the video, without another request to the source.
	k := segmentFor(s.Plan, 30)
	if rec := get(t, h, fmt.Sprintf("%s%d.m4s", base, k)); rec.Code != 200 {
		t.Fatalf("segment %d: %d %s", k, rec.Code, rec.Body)
	}
	before := requests.Load()
	for track, want := range map[int]string{3: "english at 31", 4: "spanish at 31"} {
		rec := get(t, h, fmt.Sprintf("%ssubtitles/%d/%d.vtt", base, track, k))
		if rec.Code != 200 || !strings.Contains(rec.Body.String(), "00:00:31.000 --> 00:00:33.500\n"+want) ||
			!strings.HasPrefix(rec.Body.String(), "WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0") {
			t.Errorf("track %d: %d\n%s", track, rec.Code, rec.Body)
		}
	}
	if n := requests.Load() - before; n != 0 {
		t.Errorf("reading subtitles made %d requests to the source", n)
	}
	// The part just before the start, which no run makes, doesn't hold the player up.
	began := time.Now()
	if rec := get(t, h, fmt.Sprintf("%ssubtitles/3/%d.vtt", base, k-1)); rec.Code != 200 || time.Since(began) > 5*time.Second {
		t.Errorf("before the start: %d after %v", rec.Code, time.Since(began))
	}
	// Back to the start: another run; the last segment, past what was asked for, too.
	if rec := get(t, h, base+"0.m4s"); rec.Code != 200 {
		t.Fatalf("segment 0: %d", rec.Code)
	}
	if rec := get(t, h, base+"subtitles/3/0.vtt"); !strings.Contains(rec.Body.String(), "english at 1\n") {
		t.Errorf("start: %d\n%s", rec.Code, rec.Body)
	}
	last := len(s.Plan) - 1
	get(t, h, fmt.Sprintf("%s%d.m4s", base, last))
	if rec := get(t, h, fmt.Sprintf("%ssubtitles/3/%d.vtt", base, last)); !strings.Contains(rec.Body.String(), "english at 56") ||
		strings.Count(rec.Body.String(), "english at 56") != 1 {
		t.Errorf("end: %d\n%s", rec.Code, rec.Body)
	}
	for _, p := range []string{"subtitles/6.m3u8", "subtitles/6/0.vtt", "subtitles/3/999.vtt", "subtitles/x/0.vtt", "subtitles/3.vtt"} {
		if rec := get(t, h, base+p); rec.Code != 404 {
			t.Errorf("%s: %d, want 404", p, rec.Code)
		}
	}
	m.Stop(context.Background(), s.ID)

	// Another audio track; the file's header isn't read again.
	before = requests.Load()
	audio := 1
	off := SubtitlesOff
	s, _ = start(ExternalRequest{AudioLang: "en", AudioIndex: &audio, SubtitleIndex: &off, StartMS: 30_000})
	if s.Media.Audio.Language != "spa" || s.Tracks.SubtitleIndex != SubtitlesOff || !s.Decision.VideoCopy {
		t.Errorf("chosen audio: %+v, %+v", s.Media.Audio, s.Decision)
	}
	m.Stop(context.Background(), s.ID)

	// Image subtitles are drawn into the picture.
	image := 6
	s, base = start(ExternalRequest{SubtitleIndex: &image, StartMS: 18_000})
	if s.Decision.VideoCopy || !s.Decision.BurnSubtitle {
		t.Fatalf("image subtitle: %+v", s.Decision)
	}
	get(t, h, fmt.Sprintf("%s%d.m4s", base, segmentFor(s.Plan, 18)))
	k = segmentFor(s.Plan, 30)
	seg := get(t, h, fmt.Sprintf("%s%d.m4s", base, k))
	if seg.Code != 200 {
		t.Fatalf("burned segment: %d %s", seg.Code, seg.Body)
	}
	p := filepath.Join(t.TempDir(), "seg.mp4")
	os.WriteFile(p, append(get(t, h, base+"init.mp4").Body.Bytes(), seg.Body.Bytes()...), 0o644)
	shot, err := exec.Command(ff, "-v", "error", "-i", p, "-frames:v", "1", "-vf", "scale=320:180", "-f", "image2pipe", "-c:v", "png", "-").Output()
	if err != nil {
		t.Fatal(err)
	}
	img, err := png.Decode(bytes.NewReader(shot))
	if err != nil {
		t.Fatal(err)
	}
	box, _, _, _ := img.At(160, 155).RGBA()
	clear, _, _, _ := img.At(160, 60).RGBA()
	if box < 0xc000 || clear > 0x3000 {
		t.Errorf("the subtitle isn't in the picture: box %#x, elsewhere %#x", box, clear)
	}
	if rec := get(t, h, fmt.Sprintf("%ssubtitles/3/%d.vtt", base, k)); !strings.Contains(rec.Body.String(), "english at 31") {
		t.Errorf("text subtitles while another is burned in: %d\n%s", rec.Code, rec.Body)
	}
}

// Subtitles FFmpeg can't convert don't stop the film.
func TestExternalPlaysWithoutBrokenSubtitles(t *testing.T) {
	ff := ffmpegPath(t)
	link, _ := remoteFilm(t, trackFilm(t, ff))
	m := externalManager(t, ff)
	s, err := m.StartExternal(context.Background(), ExternalRequest{UserID: 1, Title: "Film", URL: link})
	if err != nil {
		t.Fatal(err)
	}
	defer m.Stop(context.Background(), s.ID)
	s.transcoder.Job.TextSubs = []int{3, 6} // an image track can't be made into WebVTT
	h := m.StreamHandler(t.TempDir())
	base := StreamPrefix + s.ID + "/"
	if rec := get(t, h, base+"0.m4s"); rec.Code != 200 {
		t.Fatalf("segment: %d %s", rec.Code, rec.Body)
	}
	if rec := get(t, h, base+"subtitles/3/0.vtt"); rec.Code != 200 || strings.Contains(rec.Body.String(), "-->") {
		t.Errorf("subtitles: %d\n%s", rec.Code, rec.Body)
	}
}

func TestPickExternalTracks(t *testing.T) {
	res := &probe.Result{Streams: []probe.Stream{{Index: 0, Kind: "video", Codec: "h264"},
		{Index: 1, Kind: "audio", Language: "jpn", Default: true}, {Index: 2, Kind: "audio", Language: "eng"},
		{Index: 3, Kind: "audio", Language: "eng", Title: "Commentary"},
		{Index: 4, Kind: "subtitle", Codec: "hdmv_pgs_subtitle", Language: "eng"},
		{Index: 5, Kind: "subtitle", Codec: "subrip", Language: "eng"},
		{Index: 6, Kind: "subtitle", Codec: "subrip", Language: "eng", Title: "SDH", HearingImpaired: true},
		{Index: 7, Kind: "subtitle", Codec: "hdmv_pgs_subtitle", Language: "fra"},
		{Index: 8, Kind: "subtitle", Codec: "eia_608"}, {Index: 9, Kind: "subtitle", Codec: "ass"}}}
	i := func(n int) *int { return &n }
	no := false
	for name, c := range map[string]struct {
		r          ExternalRequest
		audio, sub int
	}{
		"nothing known":           {ExternalRequest{}, 1, -1},
		"language":                {ExternalRequest{AudioLang: "en"}, 2, -1},
		"foreign audio":           {ExternalRequest{AudioLang: "eng", AudioIndex: i(1)}, 1, 5},
		"off by preference":       {ExternalRequest{AudioLang: "eng", AudioIndex: i(1), SubtitleMode: "off"}, 1, -1},
		"always":                  {ExternalRequest{AudioLang: "eng", SubtitleMode: "always"}, 2, 5},
		"asked for":               {ExternalRequest{AudioIndex: i(3), SubtitleIndex: i(4)}, 3, 4},
		"off":                     {ExternalRequest{SubtitleMode: "always", AudioLang: "eng", SubtitleIndex: i(-1)}, 2, -1},
		"not in the file":         {ExternalRequest{AudioLang: "eng", AudioIndex: i(0), SubtitleIndex: i(8)}, 2, -1},
		"remembered":              {ExternalRequest{AudioLang: "jpn", Remembered: TrackChoice{AudioLang: "eng", AudioTitle: "commentary", SubtitleLang: "eng", SubtitleTitle: "SDH", SubtitleForced: &no}}, 3, 6},
		"remembered off":          {ExternalRequest{SubtitleMode: "always", AudioLang: "eng", Remembered: TrackChoice{SubtitleLang: "off"}}, 2, -1},
		"remembered, no language": {ExternalRequest{Remembered: TrackChoice{SubtitleLang: "und"}}, 1, 9},
		"image, can't turn off":   {ExternalRequest{Remembered: TrackChoice{SubtitleLang: "fre"}}, 1, -1},
		"image, with a menu":      {ExternalRequest{Remembered: TrackChoice{SubtitleLang: "fre"}, BurnSubtitles: true}, 1, 7},
		"stand-in":                {ExternalRequest{ItemID: 5, AudioLang: "eng", SubtitleMode: "always"}, 2, -1},
	} {
		if got := pickExternalTracks(res, c.r); got.AudioIndex != c.audio || got.SubtitleIndex != c.sub {
			t.Errorf("%s: audio %d subtitle %d, want %d and %d", name, got.AudioIndex, got.SubtitleIndex, c.audio, c.sub)
		}
	}
	tr := pickExternalTracks(res, ExternalRequest{})
	var names []string
	for _, r := range tr.renditions() {
		names = append(names, r.Title)
	}
	if !slices.Equal(names, []string{"English", "English – SDH", "Track 5"}) {
		t.Errorf("names %q", names)
	}
	if c := tr.Choice(i(3), i(-1)); c.AudioLang != "eng" || c.AudioTitle != "Commentary" || c.SubtitleLang != "off" {
		t.Errorf("choice %+v", c)
	}
	if c := tr.Choice(nil, i(9)); c.AudioLang != "" || c.SubtitleLang != "und" || c.SubtitleForced == nil {
		t.Errorf("choice %+v", c)
	}
}

func TestParseCues(t *testing.T) {
	got := parseCues([]byte("WEBVTT\n\n00:01.000 --> 00:02.500 line:10%\none\n\ntwo\n\n01:00:00.000 --> 01:00:01.000\nthree\n\n01:00:05.000 --> 01:00:0"))
	want := []subtitleCue{{1, 2.5, "one\ntwo"}, {3600, 3601, "three"}}
	if !slices.Equal(got, want) {
		t.Errorf("got %+v", got)
	}
	if cueTime(3725.0405) != "01:02:05.041" && cueTime(3725.0405) != "01:02:05.040" {
		t.Errorf("time %s", cueTime(3725.0405))
	}
}
