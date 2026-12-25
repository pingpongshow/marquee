package livetv

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"marquee/internal/encode"
	"marquee/internal/i18n"
)

// Idle is how long a live stream runs without anyone fetching it.
const Idle = 60 * time.Second

// SegmentSeconds is the live HLS segment length.
const SegmentSeconds = 4

var ErrUnavailable = errors.New(i18n.K("the channel isn't available right now"))

// Sessions runs live streams: FFmpeg reads the channel and writes a sliding-window HLS
// playlist, copying H.264 when the device can play it and transcoding otherwise.
type Sessions struct {
	FFmpeg, FFprobe string
	Dir             string // <transcode dir>/live
	// Encoders returns the encoders to try, best first (nvenc, qsv, vaapi, software).
	Encoders    func() []string
	QSVDevice   string
	VAAPIDevice string

	once sync.Once
	mu   sync.Mutex
	live map[string]*Session
	// pending counts streams being tuned per source, so they hold a connection (see Tune).
	pending map[string]int
	// gone remembers why recently ended streams ended, for their playlist's 410.
	gone map[string]goneInfo
}

type goneInfo struct {
	reason string
	at     time.Time
}

// Why a stream ended, as its playlist's 410 says. Players show a reason starting with
// "Stopped:"; after any other, tuning the channel again works.
const (
	ReasonPreempted     = "Stopped: a recording needed the connection"
	ReasonMoved         = "Moved to the recording's stream: tune the channel again"
	ReasonRecordingDone = "The recording this stream shared has ended: tune the channel again"
	ReasonEnded         = "This stream has ended"
	ReasonAdmin         = "Stopped: an administrator stopped it"
)

// goneText is a 410's reason in the context's language. "Stopped:" stays in English: players
// look for it to tell a stop to show the viewer from one that tuning again gets past. Other
// "Stopped:" reasons (a time limit's) are already in the viewer's language.
func goneText(ctx context.Context, reason string) string {
	switch reason {
	case ReasonPreempted:
		return "Stopped: " + i18n.T(ctx, "a recording needed the connection")
	case ReasonAdmin:
		return "Stopped: " + i18n.T(ctx, "an administrator stopped it")
	case ReasonMoved:
		return i18n.T(ctx, "Moved to the recording's stream: tune the channel again")
	case ReasonRecordingDone:
		return i18n.T(ctx, "The recording this stream shared has ended: tune the channel again")
	case ReasonEnded:
		return i18n.T(ctx, "This stream has ended")
	}
	return reason
}

// Session is one viewer's live stream.
type Session struct {
	ID         string
	ChannelID  int64
	UserID     int64
	DeviceID   int64  // the device that tuned it (0 = unknown)
	Method     string // copy, transcode
	VideoCodec string
	AudioCodec string
	Encoder    string
	// SourceID is the channel's source; Shared streams read a recording's input and use no
	// connection of their own (Tune).
	SourceID    string
	ChannelName string
	Shared      bool
	// Where and when it was tuned (the dashboard).
	Remote    bool
	ClientIP  string
	StartedAt time.Time

	users   map[int64]int // who holds it: the viewer, and others who joined it (Tune)
	ended   bool          // FFmpeg exited: what's left is served a little longer
	endedAt time.Time

	dir    string
	cancel context.CancelFunc
	done   chan struct{}
	mu     sync.Mutex
	last   time.Time
}

// Options describe the device and network for a stream.
type Options struct {
	VideoCodecs []string // codecs the device plays in HLS
	AudioCodecs []string
	MaxKbps     int  // 0 = no cap
	Remote      bool // away from home: transcode to a lighter stream
	UserAgent   string
	// SourceID and ChannelName label the stream for connection accounting (Tune).
	SourceID    string
	ChannelName string
	// DeviceID is the viewer's device (0 = unknown): changing channel on it gives up the
	// connection of the stream it was watching (Tune).
	DeviceID int64
	ClientIP string
}

type probe struct {
	Video, Audio string
	Height       int
	Interlaced   bool
}

func (m *Sessions) init() {
	m.once.Do(func() {
		m.live = map[string]*Session{}
		m.pending = map[string]int{}
		m.gone = map[string]goneInfo{}
		os.RemoveAll(m.Dir) // leftovers from a previous run
		go m.reap()
	})
}

func (m *Sessions) reap() {
	for range time.Tick(10 * time.Second) {
		m.mu.Lock()
		var idle []*Session
		for _, s := range m.live {
			s.mu.Lock()
			if time.Since(s.last) > Idle {
				idle = append(idle, s)
			}
			s.mu.Unlock()
		}
		for id, g := range m.gone {
			if time.Since(g.at) > 10*time.Minute {
				delete(m.gone, id)
			}
		}
		m.mu.Unlock()
		for _, s := range idle {
			slog.Info("ending idle live stream", "channel", s.ChannelID)
			m.Stop(s.ID)
		}
	}
}

func (m *Sessions) probe(ctx context.Context, url, ua string) (probe, error) {
	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	// A short look is enough for codecs and height, and keeps tuning quick.
	args := []string{"-v", "error", "-rw_timeout", "15000000", "-analyzeduration", "2000000", "-probesize", "2000000"}
	if ua != "" {
		args = append(args, "-user_agent", ua)
	}
	args = append(args, "-show_entries", "stream=codec_type,codec_name,height,field_order", "-of", "json", url)
	out, err := exec.CommandContext(ctx, m.FFprobe, args...).Output()
	if err != nil {
		return probe{}, fmt.Errorf("%w: %v", ErrUnavailable, err)
	}
	var r struct {
		Streams []struct {
			Type       string `json:"codec_type"`
			Codec      string `json:"codec_name"`
			FieldOrder string `json:"field_order"`
			Height     int    `json:"height"`
		} `json:"streams"`
	}
	if json.Unmarshal(out, &r) != nil {
		return probe{}, ErrUnavailable
	}
	var p probe
	for _, s := range r.Streams {
		switch {
		case s.Type == "video" && p.Video == "":
			p.Video, p.Height = s.Codec, s.Height
			p.Interlaced = s.FieldOrder != "" && s.FieldOrder != "progressive" && s.FieldOrder != "unknown"
		case s.Type == "audio" && p.Audio == "":
			p.Audio = s.Codec
		}
	}
	if p.Video == "" && p.Audio == "" {
		return p, ErrUnavailable
	}
	return p, nil
}

func newID() string {
	b := make([]byte, 16)
	rand.Read(b)
	return hex.EncodeToString(b)
}

// Start begins streaming a channel and returns once the first segments are ready.
func (m *Sessions) Start(ctx context.Context, channelID, userID int64, url string, o Options) (*Session, error) {
	m.init()
	p, err := m.probe(ctx, url, o.UserAgent)
	if err != nil {
		return nil, err
	}
	return m.start(ctx, channelID, userID, url, nil, p, o)
}

// StartShared streams a channel from a recording in progress of it: FFmpeg reads the parts
// the recorder writes in work (from near their end, following them as they grow) instead
// of opening another connection to the source. capturing reports whether the recorder is
// still writing; once it isn't and everything is read, the stream ends.
func (m *Sessions) StartShared(ctx context.Context, channelID, userID int64, work string, capturing func() bool, o Options) (*Session, error) {
	m.init()
	part, err := waitPart(ctx, work, capturing)
	if err != nil {
		return nil, err
	}
	p, err := m.probe(ctx, part, "")
	if err != nil {
		return nil, err
	}
	in := func(runCtx context.Context) (io.Reader, error) { return openTail(runCtx, work, capturing, tailBack) }
	return m.start(ctx, channelID, userID, "pipe:0", in, p, o)
}

func (m *Sessions) start(ctx context.Context, channelID, userID int64, url string, input func(context.Context) (io.Reader, error), p probe, o Options) (*Session, error) {
	copyVideo := p.Video == "h264" && slices.Contains(o.VideoCodecs, "h264") && !p.Interlaced && o.MaxKbps == 0 && !o.Remote
	copyAudio := p.Audio == "aac" && slices.Contains(o.AudioCodecs, "aac")
	encoders := []string{"software"}
	if !copyVideo && m.Encoders != nil {
		encoders = m.Encoders()
	}
	var last error
	for _, enc := range encoders {
		s := &Session{ID: newID(), ChannelID: channelID, UserID: userID, DeviceID: o.DeviceID, Encoder: enc, last: time.Now(), done: make(chan struct{}),
			SourceID: o.SourceID, ChannelName: o.ChannelName, Shared: input != nil, users: map[int64]int{userID: 1},
			Remote: o.Remote, ClientIP: o.ClientIP, StartedAt: time.Now()}
		s.Method, s.VideoCodec, s.AudioCodec = "transcode", "h264", "aac"
		if copyVideo {
			s.Method = "copy"
		}
		if copyAudio {
			s.AudioCodec = p.Audio
		}
		s.dir = filepath.Join(m.Dir, s.ID)
		if err := os.MkdirAll(s.dir, 0o755); err != nil {
			return nil, err
		}
		args := m.args(url, s.dir, p, o, copyVideo, copyAudio, enc)
		runCtx, cancel := context.WithCancel(context.Background())
		s.cancel = cancel
		cmd := exec.CommandContext(runCtx, m.FFmpeg, args...)
		var stderr bytes.Buffer
		cmd.Stderr = &stderr
		if input != nil {
			r, err := input(runCtx)
			if err != nil {
				cancel()
				os.RemoveAll(s.dir)
				return nil, fmt.Errorf("%w: %v", ErrUnavailable, err)
			}
			cmd.Stdin = r
			cmd.WaitDelay = 5 * time.Second
		}
		if err := cmd.Start(); err != nil {
			cancel()
			if c, ok := cmd.Stdin.(io.Closer); ok {
				c.Close()
			}
			os.RemoveAll(s.dir)
			return nil, err
		}
		go func() {
			cmd.Wait()
			if c, ok := cmd.Stdin.(io.Closer); ok {
				c.Close()
			}
			s.mu.Lock()
			s.ended, s.endedAt = true, time.Now()
			s.mu.Unlock()
			close(s.done)
		}()
		if err := waitReady(ctx, s); err != nil {
			cancel()
			<-s.done
			os.RemoveAll(s.dir)
			if ctx.Err() != nil {
				return nil, ctx.Err() // the viewer moved on (e.g. flicking through channels): not a failure
			}
			msg := strings.TrimSpace(stderr.String())
			if i := strings.LastIndex(msg, "\n"); i >= 0 {
				msg = msg[i+1:]
			}
			if msg == "" {
				msg = err.Error() // FFmpeg said nothing: say why we gave up (timed out, exited)
			}
			last = fmt.Errorf("%w (%s: %s)", ErrUnavailable, enc, msg)
			slog.Warn("live stream failed to start", "channel", channelID, "encoder", enc, "err", msg)
			if copyVideo {
				break // copying doesn't depend on an encoder
			}
			continue
		}
		m.mu.Lock()
		m.live[s.ID] = s
		m.mu.Unlock()
		slog.Info("live stream started", "channel", channelID, "method", s.Method, "encoder", enc, "video", p.Video, "audio", p.Audio, "shared", s.Shared)
		return s, nil
	}
	return nil, last
}

// waitReady waits for the playlist to list its first segment, or for FFmpeg to give up.
func waitReady(ctx context.Context, s *Session) error {
	ready := func() bool {
		b, err := os.ReadFile(filepath.Join(s.dir, "index.m3u8"))
		return err == nil && bytes.Contains(b, []byte("#EXTINF"))
	}
	deadline := time.Now().Add(30 * time.Second)
	for time.Now().Before(deadline) {
		if ready() {
			return nil
		}
		select {
		case <-s.done:
			if ready() { // a short source can finish before the first check
				return nil
			}
			return errors.New("ffmpeg exited")
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(250 * time.Millisecond):
		}
	}
	return errors.New("timed out")
}

func (m *Sessions) args(url, dir string, p probe, o Options, copyVideo, copyAudio bool, enc string) []string {
	a := []string{"-hide_banner", "-v", "error", "-nostdin", "-y", "-fflags", "+genpts+discardcorrupt"}
	if strings.HasPrefix(url, "http") {
		a = append(a, "-reconnect", "1", "-reconnect_streamed", "1", "-reconnect_delay_max", "5", "-rw_timeout", "15000000")
	}
	if o.UserAgent != "" && strings.HasPrefix(url, "http") {
		a = append(a, "-user_agent", o.UserAgent)
	}
	if url == "pipe:0" {
		a = append(a, "-f", "mpegts") // a recording's parts (StartShared)
	}
	if !copyVideo {
		a = append(a, encode.HWInit(enc, encode.Device(enc, m.QSVDevice, m.VAAPIDevice))...)
	}
	a = append(a, "-analyzeduration", "2000000", "-probesize", "2000000", "-i", url)
	if p.Video != "" {
		a = append(a, "-map", "0:v:0")
		if copyVideo {
			a = append(a, "-c:v", "copy")
		} else {
			// Away from home: 720p at 3 Mbps. At home: up to 1080p at 8 Mbps. A cap wins.
			h, kbps := 1080, 8000
			if o.Remote {
				h, kbps = 720, 3000
			}
			if o.MaxKbps > 0 && o.MaxKbps < kbps {
				kbps = max(o.MaxKbps-160, 500)
				if kbps < 2500 {
					h = 720
				}
				if kbps < 1200 {
					h = 480
				}
			}
			if p.Height > 0 && p.Height < h {
				h = p.Height
			}
			chain := []string{}
			if p.Interlaced {
				chain = append(chain, "yadif=mode=send_frame:deint=interlaced")
			}
			chain = append(chain, fmt.Sprintf("scale=-2:%d", h))
			switch enc {
			case "nvenc":
				chain = append(chain, "format=yuv420p", "hwupload_cuda")
			default:
				chain = append(chain, encode.PixelFormat(enc, false)...)
			}
			a = append(a, "-vf", strings.Join(chain, ","))
			switch enc {
			case "nvenc":
				a = append(a, "-c:v", "h264_nvenc", "-preset", "p4", "-tune", "ll", "-rc", "vbr", "-forced-idr", "1")
			case "qsv":
				a = append(a, "-c:v", "h264_qsv", "-preset", "veryfast", "-look_ahead", "0", "-forced_idr", "1")
			case "vaapi":
				a = append(a, "-c:v", "h264_vaapi", "-rc_mode", "VBR")
			default:
				a = append(a, "-c:v", "libx264", "-preset", "veryfast", "-tune", "zerolatency", "-profile:v", "high")
			}
			a = append(a, "-b:v", fmt.Sprintf("%dk", kbps), "-maxrate", fmt.Sprintf("%dk", kbps*3/2), "-bufsize", fmt.Sprintf("%dk", kbps*2),
				"-force_key_frames", "expr:gte(t,n_forced*2)") // every 2 s: quick starts, 4 s segments
		}
	}
	if p.Audio != "" {
		a = append(a, "-map", "0:a:0")
		if copyAudio {
			a = append(a, "-c:a", "copy")
		} else {
			a = append(a, "-c:a", "aac", "-ac", "2", "-b:a", "160k")
		}
	}
	return append(a, "-sn", "-dn", "-max_muxing_queue_size", "4096",
		// Short first segments so a channel starts within a couple of seconds.
		"-f", "hls", "-hls_init_time", "1", "-hls_time", fmt.Sprint(SegmentSeconds), "-hls_list_size", "8",
		"-hls_flags", "delete_segments+independent_segments+omit_endlist+temp_file",
		"-hls_segment_type", "mpegts", "-hls_segment_filename", filepath.Join(dir, "seg%06d.ts"),
		filepath.Join(dir, "index.m3u8"))
}

// Stop ends a stream.
func (m *Sessions) Stop(id string) bool { return m.StopWithReason(id, ReasonEnded) }

// StopWithReason ends a stream; its playlist then answers 410 with reason.
func (m *Sessions) StopWithReason(id, reason string) bool {
	m.init()
	m.mu.Lock()
	s := m.live[id]
	delete(m.live, id)
	if s != nil {
		m.gone[id] = goneInfo{reason, time.Now()}
	}
	m.mu.Unlock()
	if s == nil {
		return false
	}
	s.cancel()
	<-s.done
	os.RemoveAll(s.dir)
	return true
}

// Release lets go of a stream for one of its viewers; it stops once nobody holds it (or
// when nothing fetches it for Idle). It reports whether userID held it.
func (m *Sessions) Release(id string, userID int64, admin bool) bool {
	m.init()
	m.mu.Lock()
	s := m.live[id]
	if s == nil {
		m.mu.Unlock()
		return false
	}
	s.mu.Lock()
	held := s.users[userID] > 0
	switch {
	case held:
		if s.users[userID]--; s.users[userID] == 0 {
			delete(s.users, userID)
		}
	case admin:
		clear(s.users)
	}
	left := len(s.users)
	s.mu.Unlock()
	m.mu.Unlock()
	if !held && !admin {
		return false
	}
	if left == 0 {
		m.Stop(id)
	}
	return true
}

// join adds a viewer to a running stream (Tune, when no connection is free).
func (m *Sessions) join(s *Session, userID int64) {
	s.mu.Lock()
	s.users[userID]++
	s.last = time.Now()
	s.mu.Unlock()
}

// heldOnlyBy reports whether the stream was tuned by this viewer's device and nobody else
// has joined it, so the device changing channel leaves it with no one watching.
func (s *Session) heldOnlyBy(userID, deviceID int64) bool {
	if deviceID == 0 || s.DeviceID != deviceID || s.UserID != userID {
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.users) == 1 && s.users[userID] == 1
}

// Viewers returns who holds the stream and when it was last fetched (time limits, the
// dashboard).
func (s *Session) Viewers() (users []int64, lastFetch time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for id := range s.users {
		users = append(users, id)
	}
	slices.Sort(users)
	return users, s.last
}

// Ended reports whether a stream's FFmpeg has exited.
func (s *Session) Ended() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.ended
}

func (m *Sessions) addPending(src string, d int) {
	m.init()
	m.mu.Lock()
	m.pending[src] += d
	if m.pending[src] <= 0 {
		delete(m.pending, src)
	}
	m.mu.Unlock()
}

func (m *Sessions) pendingFor(src string) int {
	m.init()
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.pending[src]
}

// goneReason is why a recently ended stream ended ("" when unknown).
func (m *Sessions) goneReason(id string) string {
	m.init()
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.gone[id].reason
}

// Get returns a running stream.
func (m *Sessions) Get(id string) *Session {
	m.init()
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.live[id]
}

// BitrateKbps is the stream's bitrate over the segments its playlist lists (0 = not known):
// live sources don't say theirs, and a transcode's varies with the picture.
func (s *Session) BitrateKbps() int {
	b, err := os.ReadFile(filepath.Join(s.dir, "index.m3u8"))
	if err != nil {
		return 0
	}
	var seconds, length float64
	var size int64
	for _, line := range strings.Split(string(b), "\n") {
		line = strings.TrimSpace(line)
		if v, ok := strings.CutPrefix(line, "#EXTINF:"); ok {
			v, _, _ = strings.Cut(v, ",")
			length, _ = strconv.ParseFloat(v, 64)
			continue
		}
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		// A segment deleted since the playlist was read counts for neither.
		if fi, err := os.Stat(filepath.Join(s.dir, filepath.Base(line))); err == nil {
			size += fi.Size()
			seconds += length
		}
	}
	if seconds <= 0 {
		return 0
	}
	return int(float64(size) * 8 / 1000 / seconds)
}

// List returns the running streams, newest first.
func (m *Sessions) List() []*Session {
	m.init()
	m.mu.Lock()
	defer m.mu.Unlock()
	out := make([]*Session, 0, len(m.live))
	for _, s := range m.live {
		out = append(out, s)
	}
	slices.SortFunc(out, func(a, b *Session) int { return b.StartedAt.Compare(a.StartedAt) })
	return out
}

// Count is the number of running streams.
func (m *Sessions) Count() int {
	m.init()
	m.mu.Lock()
	defer m.mu.Unlock()
	return len(m.live)
}

var fileRe = regexp.MustCompile(`^(index\.m3u8|seg\d{6}\.ts)$`)

// Handler serves /api/v1/live/{session}/{file}; the session id is the credential, like
// video playback URLs (D38).
func (m *Sessions) Handler() http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		rest := strings.TrimPrefix(r.URL.Path, "/api/v1/live/")
		id, file, ok := strings.Cut(rest, "/")
		if !ok || !fileRe.MatchString(file) {
			http.NotFound(w, r)
			return
		}
		s := m.Get(id)
		if s == nil {
			reason := m.goneReason(id)
			if reason == "" {
				reason = ReasonEnded
			}
			http.Error(w, goneText(r.Context(), reason), http.StatusGone)
			return
		}
		s.mu.Lock()
		s.last = time.Now()
		// FFmpeg exited (the source or the recording it shared ended): what's left is served
		// for a little while, then the playlist says it's over, so players can tune again.
		over := s.ended && time.Since(s.endedAt) > 15*time.Second && file == "index.m3u8"
		s.mu.Unlock()
		if over {
			reason := ReasonEnded
			if s.Shared {
				reason = ReasonRecordingDone
			}
			http.Error(w, goneText(r.Context(), reason), http.StatusGone)
			return
		}
		path := filepath.Join(s.dir, file)
		if file == "index.m3u8" {
			w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
			w.Header().Set("Cache-Control", "no-cache")
		} else {
			w.Header().Set("Content-Type", "video/mp2t")
		}
		http.ServeFile(w, r, path)
	})
}
