package playback

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"log/slog"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"
)

// Text subtitles of a remote file. Extracting a track by itself means reading the whole file,
// which for a film on demand would be a second download from its source, and a second
// connection many sources don't allow. So the FFmpeg run that makes the video also writes
// every text track to a WebVTT file as it reads past it (Job.TextSubs), and the renditions
// are served in segments that match the video's: a subtitle segment is ready once the video
// segment over the same time is.

const (
	// subtitleGrace is how long after its video segment a subtitle segment is taken as
	// complete, when the next video segment isn't there yet to show FFmpeg has moved on.
	subtitleGrace = 1500 * time.Millisecond
	// subtitleBehind is how long a request for a part before where the conversion started waits
	// for a seek back to it. hls.js asks for the part just before a resume point: made to wait
	// for something that never comes, it loads no later subtitles either.
	subtitleBehind = time.Second
	// subtitleWait is how long a request waits for the video to get there.
	subtitleWait = 45 * time.Second
)

var errNoSubtitle = errors.New("no such subtitle")

type subtitleCue struct {
	start, end float64 // seconds
	text       string
}

// parseCues reads FFmpeg's WebVTT, which may still be being written: a last cue that isn't
// whole yet is left out.
func parseCues(data []byte) []subtitleCue {
	if i := bytes.LastIndexByte(data, '\n'); i >= 0 {
		data = data[:i+1]
	} else {
		return nil
	}
	var out []subtitleCue
	var cur *subtitleCue
	flush := func() {
		if cur != nil && cur.text != "" && cur.end > cur.start {
			out = append(out, *cur)
		}
		cur = nil
	}
	for line := range strings.Lines(string(data)) {
		line = strings.TrimRight(line, "\r\n")
		if from, to, ok := strings.Cut(line, " --> "); ok {
			start, ok1 := parseCueTime(from)
			to, _, _ = strings.Cut(to, " ") // settings follow the end time
			end, ok2 := parseCueTime(to)
			if ok1 && ok2 {
				flush()
				cur = &subtitleCue{start: start, end: end}
				continue
			}
		}
		if cur == nil || strings.TrimSpace(line) == "" {
			continue // a blank line would end the cue early
		}
		if cur.text != "" {
			cur.text += "\n"
		}
		cur.text += line
	}
	flush()
	return out
}

// parseCueTime reads [hh:]mm:ss.mmm.
func parseCueTime(s string) (float64, bool) {
	parts := strings.Split(strings.TrimSpace(s), ":")
	if len(parts) < 2 || len(parts) > 3 {
		return 0, false
	}
	var total float64
	for _, p := range parts {
		v, err := strconv.ParseFloat(p, 64)
		if err != nil || v < 0 {
			return 0, false
		}
		total = total*60 + v
	}
	return total, true
}

func cueTime(s float64) string {
	ms := int64(math.Round(s * 1000))
	return fmt.Sprintf("%02d:%02d:%02d.%03d", ms/3_600_000, ms/60_000%60, ms/1000%60, ms%1000)
}

// subtitleFile is where a run writes a text track.
func subtitleFile(dir string, index, run int) string {
	return filepath.Join(dir, fmt.Sprintf("sub-%d-%d.vtt", index, run))
}

// subtitlesReady reports whether the subtitles over video segment k have been written.
func (t *Transcoder) subtitlesReady(k int) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	if len(t.Job.TextSubs) == 0 {
		return true // given up on (waitFor): there are none to wait for
	}
	if t.cmd != nil {
		t.refreshProduced()
	}
	exited := t.cmd != nil && isClosed(t.exited)
	if exited && t.exitErr == nil && k >= t.startSeg {
		return true // read to the end of the file
	}
	at, ok := t.covered[k]
	if !ok {
		return false
	}
	_, next := t.covered[k+1]
	return next || exited || time.Since(at) > subtitleGrace
}

// willReach reports whether the current run gets to segment k as it goes on.
func (t *Transcoder) willReach(k int) bool {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.gen == 0 {
		return k >= t.lastRequest // not started yet: it will start there
	}
	return k >= t.startSeg && !(t.cmd != nil && isClosed(t.exited))
}

// transcoders lists the session's conversions: the main one and any lower variants in use.
func (s *Session) transcoders() []*Transcoder {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := []*Transcoder{s.transcoder}
	for _, r := range s.rungs {
		if r.t != nil {
			out = append(out, r.t)
		}
	}
	return out
}

// subtitleSegment returns the cues of a text track shown during video segment k, waiting for
// the video to get there. It never starts or moves the conversion: the player's video
// requests do.
func (s *Session) subtitleSegment(ctx context.Context, index, k int) ([]subtitleCue, error) {
	if s.transcoder == nil || k < 0 || k >= len(s.Plan) ||
		!slices.ContainsFunc(s.TextSubs, func(t SubtitleRendition) bool { return t.ID == int64(index) }) {
		return nil, errNoSubtitle
	}
	deadline := time.Now().Add(subtitleWait)
	reachable := time.Now()
	for !slices.ContainsFunc(s.transcoders(), func(t *Transcoder) bool { return t.subtitlesReady(k) }) {
		if s.transcoder.isStopped() {
			return nil, errStopped
		}
		if time.Now().After(deadline) {
			return nil, ErrSegmentTimeout
		}
		if slices.ContainsFunc(s.transcoders(), func(t *Transcoder) bool { return t.willReach(k) }) {
			reachable = time.Now()
		} else if time.Since(reachable) > subtitleBehind {
			break // what there is of it: nothing, or the end of an earlier run
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(100 * time.Millisecond):
		}
	}
	from, to := s.Plan[k], math.Inf(1)
	if k+1 < len(s.Plan) {
		to = s.Plan[k+1]
	}
	// Each run (a seek starts one) wrote the part it read; a part read twice is there twice.
	var out []subtitleCue
	seen := map[subtitleCue]bool{}
	for _, t := range s.transcoders() {
		files, _ := filepath.Glob(filepath.Join(t.Job.Dir, fmt.Sprintf("sub-%d-*.vtt", index)))
		for _, f := range files {
			data, err := os.ReadFile(f)
			if err != nil {
				continue
			}
			for _, c := range parseCues(data) {
				if c.start < to && c.end > from && !seen[c] {
					seen[c] = true
					out = append(out, c)
				}
			}
		}
	}
	slices.SortStableFunc(out, func(a, b subtitleCue) int {
		switch {
		case a.start < b.start:
			return -1
		case a.start > b.start:
			return 1
		}
		return 0
	})
	return out, nil
}

// serveExternalSubtitle serves a rendition's playlist (<index>.m3u8) and segments
// (<index>/<k>.vtt).
func serveExternalSubtitle(w http.ResponseWriter, r *http.Request, s *Session, name string) {
	if base, ok := strings.CutSuffix(name, ".m3u8"); ok {
		index, err := strconv.Atoi(base)
		if err != nil || !slices.ContainsFunc(s.TextSubs, func(t SubtitleRendition) bool { return t.ID == int64(index) }) {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		w.Header().Set("Cache-Control", "no-cache")
		w.Write(planPlaylist(s.Plan, s.Media.DurationMS, "", fmt.Sprintf("%d/%%d.vtt", index)))
		return
	}
	track, seg, _ := strings.Cut(strings.TrimSuffix(name, ".vtt"), "/")
	index, err1 := strconv.Atoi(track)
	k, err2 := strconv.Atoi(seg)
	if err1 != nil || err2 != nil {
		http.NotFound(w, r)
		return
	}
	cues, err := s.subtitleSegment(r.Context(), index, k)
	switch {
	case errors.Is(err, errNoSubtitle):
		http.NotFound(w, r)
		return
	case r.Context().Err() != nil:
		return // the player gave up on it, as hls.js does while it starts: nothing went wrong
	case err != nil:
		if errors.Is(err, ErrSegmentTimeout) {
			slog.Info("subtitles not ready in time", "session", s.ID, "track", index, "segment", k)
		}
		http.Error(w, "subtitles unavailable", http.StatusServiceUnavailable)
		return
	}
	w.Header().Set("Content-Type", "text/vtt; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache") // a later run may have read more of it
	var b strings.Builder
	b.WriteString("WEBVTT\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n")
	for _, c := range cues {
		fmt.Fprintf(&b, "\n%s --> %s\n%s\n", cueTime(c.start), cueTime(c.end), c.text)
	}
	w.Write([]byte(b.String()))
}
