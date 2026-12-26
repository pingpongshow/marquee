package playback

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"sync"
	"syscall"
	"time"
)

var ErrSegmentTimeout = errors.New("transcoder didn't produce the segment in time")

// ErrPastEnd is a segment the playlist lists after where the file really ends: FFmpeg reached
// the end of its input without it. A remote file's stated length (a source's own figure, or
// a probe that couldn't read the whole file) can be a few seconds longer than the file, and
// the playlist's fixed-length segments then run past it.
var ErrPastEnd = errors.New("segment past the end of the file")

// pastEndSlack is how far short of its stated length a file may end for its missing last
// segments to count as past the end rather than as a failure.
const pastEndSlack = 60.0

// Transcoder runs FFmpeg for one session, restarting it on seeks, pausing it when it runs too
// far ahead of the viewer, and falling back to the next encoder if one fails.
type Transcoder struct {
	FFmpeg        string
	Job           Job      // template; StartSegment and Encoder are set per run; Plan is fixed
	Encoders      []string // fallback order, e.g. nvenc, qsv, software
	TotalSegments int
	ThrottleAhead int // segments allowed ahead of the last request before pausing
	// Redact, when set, cleans FFmpeg's messages before they are logged or returned: a
	// remote input's link may hold a password (movies on demand).
	Redact func(string) string
	// Playhead, when set, is the segment the viewer is watching (from progress reports), or
	// -1 if unknown. Old segments are pruned behind it rather than behind the last request:
	// players buffer far ahead (hls.js several minutes), so the last request can be dozens
	// of segments past what is on screen. It's called without t.mu held.
	Playhead func() int

	mu          sync.Mutex
	encIdx      int
	cmd         *exec.Cmd
	exited      chan struct{}
	exitErr     error
	stderr      *tailBuffer
	startSeg    int
	produced    int               // highest complete segment of the current run, startSeg-1 if none
	covered     map[int]time.Time // segments made by any run (kept when pruned), and when seen
	lastRequest int
	paused      bool
	stopped     bool
	gen         int // bumped by each start, so one superseded while it waited backs off
	stopOnce    sync.Once
	quit        chan struct{}
}

// running reports whether FFmpeg is currently running.
func (t *Transcoder) running() bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.cmd != nil && !isClosed(t.exited)
}

func (t *Transcoder) isStopped() bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.stopped
}

func (t *Transcoder) Encoder() string {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.Encoders[t.encIdx]
}

func (t *Transcoder) segPath(k int) string { return filepath.Join(t.Job.Dir, strconv.Itoa(k)+".m4s") }

// plan returns the segment start times.
func (t *Transcoder) plan() []float64 {
	if t.Job.Plan != nil {
		return t.Job.Plan
	}
	return FixedPlan(int64(t.TotalSegments) * SegmentSeconds * 1000)
}

func exists(p string) bool {
	_, err := os.Stat(p)
	return err == nil
}

var errStopped = errors.New("session stopped")

// start launches FFmpeg at segment k. Caller holds t.mu.
func (t *Transcoder) start(k int) error {
	if t.stopped {
		return errStopped
	}
	t.gen++
	gen := t.gen
	t.killLocked() // releases t.mu while the old run exits
	switch {
	case t.stopped:
		return errStopped // stopped meanwhile: don't bring FFmpeg back
	case t.gen != gen || t.cmd != nil:
		return nil // another request started a run meanwhile; it serves this one too
	}
	if err := os.MkdirAll(t.Job.Dir, 0o755); err != nil {
		return err
	}
	job := t.Job
	job.StartSegment = k
	job.Encoder = t.Encoders[t.encIdx]
	job.SubRun = t.gen
	cmd := exec.Command(t.FFmpeg, job.Args()...)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	t.stderr = &tailBuffer{max: 4096}
	cmd.Stderr = t.stderr
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	slog.Debug("transcode started", "dir", job.Dir, "segment", k, "encoder", job.Encoder)
	t.cmd, t.startSeg, t.produced, t.paused = cmd, k, k-1, false
	t.exited, t.exitErr = make(chan struct{}), nil
	exited := t.exited
	plan := t.plan()
	go func() {
		var waitErr error
		waited := false
		wait := func() error {
			if !waited {
				waitErr, waited = cmd.Wait(), true
			}
			return waitErr
		}
		// The last segment is kept only if FFmpeg finished the file normally.
		splitErr := splitFragments(stdout, job.Dir, plan, k, func() bool { return wait() == nil })
		if splitErr != nil && !waited {
			syscall.Kill(-cmd.Process.Pid, syscall.SIGKILL)
		}
		err := wait()
		if err == nil && splitErr != nil {
			err = splitErr
		}
		t.mu.Lock()
		if t.cmd == cmd {
			t.exitErr = err
		}
		t.mu.Unlock()
		close(exited)
	}()
	if t.quit == nil {
		t.quit = make(chan struct{})
		go t.throttleLoop()
	}
	return nil
}

func (t *Transcoder) killLocked() {
	if t.cmd == nil || t.cmd.Process == nil {
		return
	}
	pgid := -t.cmd.Process.Pid
	syscall.Kill(pgid, syscall.SIGCONT) // a paused process can't handle SIGKILL promptly otherwise
	syscall.Kill(pgid, syscall.SIGKILL)
	exited := t.exited
	t.cmd = nil
	t.mu.Unlock()
	select {
	case <-exited:
	case <-time.After(5 * time.Second):
	}
	t.mu.Lock()
}

// refreshProduced advances the count of finished segments. A segment file only appears
// once it is complete (splitFragments renames it into place). Caller holds t.mu.
func (t *Transcoder) refreshProduced() {
	for exists(t.segPath(t.produced + 1)) {
		t.produced++
		if len(t.Job.TextSubs) > 0 {
			if t.covered == nil {
				t.covered = map[int]time.Time{}
			}
			if _, ok := t.covered[t.produced]; !ok {
				t.covered[t.produced] = time.Now()
			}
		}
	}
}

// Init returns the fMP4 initialization segment, starting FFmpeg if needed.
func (t *Transcoder) Init(ctx context.Context) (string, error) {
	p := filepath.Join(t.Job.Dir, "init.mp4")
	t.mu.Lock()
	if t.stopped {
		t.mu.Unlock()
		return "", errStopped
	}
	if t.cmd == nil && !exists(p) {
		if err := t.start(t.lastRequest); err != nil {
			t.mu.Unlock()
			return "", err
		}
	}
	start := t.startSeg
	t.mu.Unlock()
	// init.mp4 is written before the first segment; wait for that segment so playback can go on.
	if err := t.waitFor(ctx, t.segPath(start), start); err != nil {
		return "", err
	}
	return p, nil
}

// endsNearStatedEnd reports whether the run that just finished cleanly ended within
// pastEndSlack of the file's stated end (the playlist's), so the segments after its last one
// are past the real end; t.mu is held. Further short, it's a failure (a source that cut off).
func (t *Transcoder) endsNearStatedEnd() bool {
	plan := t.plan()
	if len(plan) == 0 {
		return false
	}
	stated := plan[len(plan)-1] + SegmentSeconds // where the last listed segment ends, at most
	ended := t.Job.SegmentStart(t.produced + 1)  // where the last produced one ends
	return stated-ended <= pastEndSlack
}

// Segment returns the path of segment k once it exists.
func (t *Transcoder) Segment(ctx context.Context, k int) (string, error) {
	if k < 0 || k >= t.TotalSegments {
		return "", fmt.Errorf("segment %d out of range", k)
	}
	p := t.segPath(k)
	t.mu.Lock()
	if t.stopped {
		t.mu.Unlock()
		return "", errStopped
	}
	t.lastRequest = k
	if t.paused && t.cmd != nil {
		syscall.Kill(-t.cmd.Process.Pid, syscall.SIGCONT)
		t.paused = false
	}
	if exists(p) {
		t.mu.Unlock()
		return p, nil
	}
	t.refreshProduced()
	running := t.cmd != nil && t.exitErr == nil && !isClosed(t.exited)
	// Restart when the viewer jumped behind this run or well ahead of what it has produced.
	if !running || k < t.startSeg || k > t.produced+3 {
		if t.gen > 0 {
			// A restart mid-playback is a pause the viewer sees: logged, with why, so stalls
			// and freezes can be traced (the first start is logged as "playback started").
			why := "behind this run"
			switch {
			case !running:
				why = "transcoder not running"
			case k > t.produced+3:
				why = "ahead of this run"
			}
			slog.Info("transcode restarted", "session", filepath.Base(t.Job.Dir), "segment", k, "reason", why,
				"run", fmt.Sprintf("%d-%d", t.startSeg, t.produced))
		}
		if err := t.start(k); err != nil {
			t.mu.Unlock()
			return "", err
		}
	}
	t.mu.Unlock()
	return p, t.waitFor(ctx, p, k)
}

// startAfreshLocked starts again at segment k (or, below 0, where the viewer is) with the old
// runs' files deleted: a new encoder's init segment won't match them. Caller holds t.mu.
func (t *Transcoder) startAfreshLocked(k int) error {
	os.RemoveAll(t.Job.Dir)
	t.covered = nil
	if k < 0 {
		k = t.lastRequest
	}
	return t.start(k)
}

func isClosed(c chan struct{}) bool {
	if c == nil {
		return true
	}
	select {
	case <-c:
		return true
	default:
		return false
	}
}

// waitFor waits until p exists. If FFmpeg fails before producing anything, it retries with
// the next encoder.
func (t *Transcoder) waitFor(ctx context.Context, p string, k int) error {
	deadline := time.Now().Add(45 * time.Second)
	for {
		if exists(p) {
			return nil
		}
		t.mu.Lock()
		if t.stopped {
			t.mu.Unlock()
			return errStopped // the session ended meanwhile: not a transcoder failure
		}
		exited := isClosed(t.exited)
		failed := exited && t.exitErr != nil
		noOutput := t.produced < t.startSeg && !exists(t.segPath(t.startSeg))
		if failed && noOutput && t.encIdx+1 < len(t.Encoders) {
			slog.Warn("encoder failed; falling back", "encoder", t.Encoders[t.encIdx], "next", t.Encoders[t.encIdx+1],
				"err", t.exitErr, "ffmpeg", t.stderrText())
			t.encIdx++
			if err := t.startAfreshLocked(k); err != nil {
				t.mu.Unlock()
				return err
			}
			t.mu.Unlock()
			continue
		}
		if failed && noOutput && len(t.Job.TextSubs) > 0 {
			// Subtitles FFmpeg can't convert end the whole run: play without them.
			slog.Warn("conversion failed; trying without subtitles", "err", t.exitErr, "ffmpeg", t.stderrText())
			t.Job.TextSubs, t.encIdx = nil, 0
			if err := t.startAfreshLocked(k); err != nil {
				t.mu.Unlock()
				return err
			}
			t.mu.Unlock()
			continue
		}
		if exited && !exists(p) {
			err := t.exitErr
			msg := t.stderrText()
			t.refreshProduced()
			pastEnd := err == nil && k >= t.startSeg && k > t.produced && t.endsNearStatedEnd()
			t.mu.Unlock()
			if pastEnd {
				return ErrPastEnd
			}
			if err == nil {
				return fmt.Errorf("transcoder finished without producing %s", filepath.Base(p))
			}
			return fmt.Errorf("transcoder failed: %v: %s", err, msg)
		}
		t.mu.Unlock()
		if time.Now().After(deadline) {
			return ErrSegmentTimeout
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(100 * time.Millisecond):
		}
	}
}

// throttleLoop pauses FFmpeg when it is far ahead of the viewer and prunes old segments.
func (t *Transcoder) throttleLoop() {
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	for {
		select {
		case <-t.quit:
			return
		case <-tick.C:
		}
		viewer := -1
		if t.Playhead != nil {
			viewer = t.Playhead() // before locking: it reads the session
		}
		t.mu.Lock()
		if t.cmd != nil && !isClosed(t.exited) {
			t.refreshProduced()
			ahead := t.produced - t.lastRequest
			switch {
			case !t.paused && ahead > t.ThrottleAhead:
				syscall.Kill(-t.cmd.Process.Pid, syscall.SIGSTOP)
				t.paused = true
			case t.paused && ahead <= t.ThrottleAhead/2:
				syscall.Kill(-t.cmd.Process.Pid, syscall.SIGCONT)
				t.paused = false
			}
		}
		t.pruneLocked(viewer)
		t.mu.Unlock()
	}
}

// Pruning keeps pruneBehind segments behind the viewer for small rewinds, deleting up to
// pruneWindow older ones per pass. maxPlayheadLag bounds how far the reported playhead may
// trail the last request before it's taken as stale (a client that stopped reporting
// progress would otherwise keep a whole film's segments).
const (
	pruneBehind    = 10
	pruneWindow    = 20
	maxPlayheadLag = 150
)

// pruneLocked deletes old segments behind the viewer (the playhead segment, or -1 for
// unknown, when the last request stands in for it). Caller holds t.mu.
//
// Pruning behind the last request alone deleted segments the viewer hadn't reached yet:
// with copied video FFmpeg finishes a whole episode in a second, hls.js fetches minutes
// ahead, and then the segments at and just after the playhead were gone. Anything that
// asks for them again (Safari evicting buffered media, hls.js reloading a fragment it
// couldn't fully append) restarted FFmpeg mid-playback: stalls, skips and audio glitches.
func (t *Transcoder) pruneLocked(viewer int) {
	ref := t.lastRequest
	if viewer >= 0 && viewer < ref {
		ref = max(viewer, ref-maxPlayheadLag)
	}
	for k := ref - pruneBehind - pruneWindow; k < ref-pruneBehind; k++ {
		if k >= 0 {
			os.Remove(t.segPath(k))
		}
	}
}

// stderrText is the end of FFmpeg's messages, redacted. Caller holds t.mu.
func (t *Transcoder) stderrText() string {
	msg := t.stderr.String()
	if t.Redact != nil {
		msg = t.Redact(msg)
	}
	return msg
}

// Suspend ends FFmpeg but keeps the session's segments; the next request starts it again
// where the viewer is (a film left paused shouldn't hold a transcode, or the source's
// connection, open).
func (t *Transcoder) Suspend() {
	t.mu.Lock()
	defer t.mu.Unlock()
	if !t.stopped {
		t.killLocked()
	}
}

// Stop kills FFmpeg and deletes the session's files.
func (t *Transcoder) Stop() {
	t.stopOnce.Do(func() {
		t.mu.Lock()
		t.stopped = true
		t.killLocked()
		if t.quit != nil {
			close(t.quit)
		}
		t.mu.Unlock()
		os.RemoveAll(t.Job.Dir)
	})
}

// Playlist renders the VOD media playlist: fixed-length segments covering the duration.
func Playlist(durationMS int64) []byte {
	var b bytes.Buffer
	b.WriteString("#EXTM3U\n#EXT-X-VERSION:7\n")
	fmt.Fprintf(&b, "#EXT-X-TARGETDURATION:%d\n", SegmentSeconds)
	b.WriteString("#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MEDIA-SEQUENCE:0\n#EXT-X-INDEPENDENT-SEGMENTS\n")
	b.WriteString("#EXT-X-MAP:URI=\"init.mp4\"\n")
	total := float64(durationMS) / 1000
	for i := 0; i < SegmentCount(durationMS); i++ {
		d := float64(SegmentSeconds)
		if rem := total - float64(i*SegmentSeconds); rem < d {
			d = rem
		}
		fmt.Fprintf(&b, "#EXTINF:%.3f,\n%d.m4s\n", d, i)
	}
	b.WriteString("#EXT-X-ENDLIST\n")
	return b.Bytes()
}

func SegmentCount(durationMS int64) int {
	n := int((durationMS + SegmentSeconds*1000 - 1) / (SegmentSeconds * 1000))
	return max(n, 1)
}

// tailBuffer keeps the last bytes written (FFmpeg's stderr for error messages).
type tailBuffer struct {
	mu  sync.Mutex
	buf []byte
	max int
}

func (b *tailBuffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.buf = append(b.buf, p...)
	if len(b.buf) > b.max {
		b.buf = b.buf[len(b.buf)-b.max:]
	}
	return len(p), nil
}

func (b *tailBuffer) String() string {
	if b == nil {
		return ""
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	return string(bytes.TrimSpace(b.buf))
}
