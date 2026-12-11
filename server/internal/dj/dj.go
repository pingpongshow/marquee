// Package dj serves DJm Studio, the Mac DJ app (DJ-1…DJ-11): it has Soundprint hear whole tracks
// for their beat grid, key, energy, sections, vocals and mix points, keeps the results, lists
// tracks with them, suggests what to play next and turns plain-language requests into set
// goals with the local language model. Everything is off until an admin turns the DJ app on.
//
// Library files are never changed: the analysis, people's cues and grid nudges live in the
// database only, and tracks are served as they are (see Playable).
package dj

import (
	"context"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"math"
	"sort"
	"strings"
	"sync"
	"time"

	"marquee/internal/ai"
	"marquee/internal/i18n"
	"marquee/internal/soundprint"
)

var (
	// ErrUnavailable: Soundprint isn't running, or is too old to do DJ analysis.
	ErrUnavailable = errors.New(i18n.K("Soundprint analysis isn't running"))
	// ErrNotFound: no such track, or not one the caller can see.
	ErrNotFound = errors.New("not found")
)

// Service owns the DJ analysis and what's built on it.
type Service struct {
	DB     *sql.DB
	Client *soundprint.Client
	// Enabled reports the DJ app setting (off by default).
	Enabled func() bool
	// SmartMixes reports the smart mixes setting (nil = off): the analysis runs while it or
	// the DJ app is on, and Marquee's own mixes and crossfades use it.
	SmartMixes func() bool
	// Sound gives tracks' Soundprint embeddings and co-plays for "sounds alike" (nil = none).
	Sound *soundprint.Service
	// AI turns plain-language requests into set goals (nil or off = not offered).
	AI *ai.Client

	mu      sync.Mutex
	running bool
	done    int
	total   int

	// Tracks someone wants now (added to a set, loaded on a deck, planned by AI mode),
	// analysed one at a time outside the maintenance window.
	prioMu sync.Mutex
	prio   []int64
	wake   chan struct{}

	// Raw energies, sorted, for 0–1 levels: the DJ analysis's (whole tracks) and Soundprint's
	// rougher estimate (an excerpt from the middle). The two are measured differently, so each
	// is placed among its own kind.
	energyMu sync.Mutex
	energies map[energySource][]float64
	energyAt map[energySource]time.Time
}

// energySource says which measurement a raw energy is.
type energySource int

const (
	djEnergy energySource = iota // the DJ analysis
	spEnergy                     // Soundprint's estimate, before the DJ analysis
)

// Status is what the app and Settings show.
type Status struct {
	Enabled             bool
	SoundprintAvailable bool
	AIAvailable         bool
	Running             bool
	Analyzed, Failed    int
	Total, Unsupported  int
	Progress, RunTotal  int
}

func (s *Service) Status(ctx context.Context) Status {
	st := Status{Enabled: s.Enabled != nil && s.Enabled()}
	if s.Client == nil {
		// No Soundprint configured.
	} else if h, err := s.Client.Health(ctx); err == nil && h.DJ != "" {
		st.SoundprintAvailable = true
	}
	st.AIAvailable = s.AI != nil && s.AI.Enabled()
	s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM items WHERE type = 'track'`).Scan(&st.Total)
	s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FILTER (WHERE error IS NULL), COUNT(*) FILTER (WHERE error IS NOT NULL AND NOT `+transientSQL("error")+`) FROM dj_analysis`).Scan(&st.Analyzed, &st.Failed)
	st.Unsupported = s.unsupportedCount(ctx)
	s.mu.Lock()
	st.Running, st.Progress, st.RunTotal = s.running, s.done, s.total
	s.mu.Unlock()
	return st
}

// Progress is the task's activity indicator.
func (s *Service) Progress() (int, int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !s.running {
		return 0, 0
	}
	return s.done, s.total
}

type pending struct {
	itemID, fileID int64
	path           string
}

// analysisVersion is the DJ analysis id the sidecar offers, or ErrUnavailable.
func (s *Service) analysisVersion(ctx context.Context) (string, error) {
	if s.Client == nil {
		return "", ErrUnavailable
	}
	h, err := s.Client.Health(ctx)
	if err != nil {
		return "", fmt.Errorf("%w: %v", ErrUnavailable, err)
	}
	if h.DJ == "" {
		return "", fmt.Errorf("%w: it doesn't offer DJ analysis (update the Soundprint container)", ErrUnavailable)
	}
	return h.DJ, nil
}

// djWorkers is how many tracks the sidecar analyses at once (0 when it doesn't say).
func (s *Service) djWorkers(ctx context.Context) int {
	if s.Client == nil {
		return 0
	}
	h, err := s.Client.Health(ctx)
	if err != nil {
		return 0
	}
	return h.DJWorkers
}

// Analysing reports whether tracks are analysed: while the DJ app or smart mixes are on.
func (s *Service) Analysing() bool {
	return (s.Enabled != nil && s.Enabled()) || (s.SmartMixes != nil && s.SmartMixes())
}

// Analyze hears every track without a current DJ analysis, newest first. It runs as a
// scheduled task in the maintenance window and after library scans.
func (s *Service) Analyze(ctx context.Context) (string, error) {
	if !s.Analysing() {
		return i18n.K("DJ analysis is turned off"), nil
	}
	version, err := s.analysisVersion(ctx)
	for wait := 0; err != nil && wait < 24; wait++ { // the sidecar may still be starting
		select {
		case <-ctx.Done():
			return "", ctx.Err()
		case <-time.After(5 * time.Second):
		}
		version, err = s.analysisVersion(ctx)
	}
	if err != nil {
		return "", err
	}
	s.mu.Lock()
	if s.running {
		s.mu.Unlock()
		return i18n.K("Already running"), nil
	}
	s.running, s.done, s.total = true, 0, 0
	s.mu.Unlock()
	defer func() {
		s.mu.Lock()
		s.running = false
		s.mu.Unlock()
	}()
	todo, err := s.pendingTracks(ctx, version, nil)
	if err != nil {
		return "", err
	}
	s.mu.Lock()
	s.total = len(todo)
	s.mu.Unlock()
	if len(todo) == 0 {
		var n int
		s.DB.QueryRowContext(ctx, `SELECT COUNT(*) FROM dj_analysis WHERE error IS NULL`).Scan(&n)
		return fmt.Sprintf("All %d tracks analysed", n), nil
	}
	// A few tracks per request, with enough requests at once to keep the sidecar's workers busy
	// (twice as many tracks as workers, so each next track's vocals are heard while others are
	// analysed). An older sidecar, which doesn't say, gets one request at a time as before.
	const batch = 4
	inFlight := 1
	if w := s.djWorkers(ctx); w > 0 {
		inFlight = max(1, (2*w+batch-1)/batch)
	}
	slog.Info("dj analysis starting", "tracks", len(todo), "version", version, "requests", inFlight)
	start := time.Now()
	analysed, failed, retry, done := 0, 0, 0, 0
	var (
		mu       sync.Mutex
		firstErr error
		wg       sync.WaitGroup
	)
	work, cancel := context.WithCancel(ctx)
	defer cancel()
	chunks := make(chan []pending)
	for range inFlight {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for c := range chunks {
				a, f, r, err := s.analyzeChunk(work, c)
				mu.Lock()
				retry += r
				if err == nil && retry > maxRetries {
					err = fmt.Errorf("%w: its analysis keeps failing (%d tracks left for the next run)", ErrUnavailable, retry)
				}
				if err != nil && firstErr == nil && work.Err() == nil {
					firstErr = fmt.Errorf("after %d tracks: %w", analysed, err)
					cancel()
				}
				analysed, failed, done = analysed+a, failed+f, done+len(c)
				s.mu.Lock()
				s.done = done
				s.mu.Unlock()
				mu.Unlock()
			}
		}()
	}
	stopped := false
feed:
	for i := 0; i < len(todo); i += batch {
		if !s.Analysing() {
			stopped = true
			break
		}
		select {
		case chunks <- todo[i:min(i+batch, len(todo))]:
		case <-work.Done():
			break feed
		}
	}
	close(chunks)
	wg.Wait()
	if ctx.Err() != nil {
		return "", ctx.Err()
	}
	if firstErr != nil {
		return "", firstErr
	}
	if stopped {
		return fmt.Sprintf("Stopped (turned off) after %d tracks", analysed), nil
	}
	s.forgetEnergies()
	msg := fmt.Sprintf("Analysed %d tracks in %s", analysed, time.Since(start).Round(time.Second))
	if failed > 0 {
		msg += fmt.Sprintf(" (%d unreadable)", failed)
	}
	if retry > 0 {
		msg += fmt.Sprintf(" (%d left for the next run)", retry)
	}
	slog.Info("dj analysis finished", "analysed", analysed, "failed", failed, "retry", retry, "took", time.Since(start).Round(time.Second))
	return msg, nil
}

// maxRetries is how many tracks a run leaves for later, because Soundprint had trouble rather
// than the file, before it stops: Soundprint isn't well, and the next run tries again.
const maxRetries = 50

// transientSQL matches a stored failure that was Soundprint's trouble, not the file's: a worker
// process that crashed (which used to fail every track after it), a decoder that couldn't
// start, or "the analysis crashed on this file" from Soundprint 1.15.1, whose workers crashed on
// every track (a shared numba cache; a file that really crashes it now says "this file crashes
// the analysis" and stays failed). Those tracks count as not analysed yet, and are tried again.
func transientSQL(col string) string {
	return "(" + col + " LIKE '%process pool%' OR " + col + " LIKE '%Resource temporarily unavailable%' OR " + col + " = 'the analysis crashed on this file')"
}

// transient is transientSQL for a message just received.
func transient(msg string) bool {
	return strings.Contains(msg, "process pool") || strings.Contains(msg, "Resource temporarily unavailable")
}

// pendingTracks lists tracks without a current analysis (all of them, or only ids), newest
// first. A failed track is tried again only when the analysis version changes, unless it
// failed because of Soundprint (transientSQL).
func (s *Service) pendingTracks(ctx context.Context, version string, ids []int64) ([]pending, error) {
	q := `SELECT i.id, f.id, f.path FROM items i
		JOIN media_versions v ON v.item_id = i.id JOIN media_files f ON f.version_id = v.id AND f.part_index = 0
		LEFT JOIN dj_analysis d ON d.item_id = i.id
		WHERE i.type = 'track' AND f.available = 1
		  AND (d.item_id IS NULL OR d.file_id != f.id OR d.version != ? OR ` + transientSQL("d.error") + `)`
	args := []any{version}
	if ids != nil {
		if len(ids) == 0 {
			return nil, nil
		}
		q += ` AND i.id IN (` + placeholders(len(ids)) + `)`
		for _, id := range ids {
			args = append(args, id)
		}
	}
	q += ` GROUP BY i.id ORDER BY i.added_at DESC, i.id DESC`
	rows, err := s.DB.QueryContext(ctx, q, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []pending
	for rows.Next() {
		var p pending
		if err := rows.Scan(&p.itemID, &p.fileID, &p.path); err != nil {
			return nil, err
		}
		out = append(out, p)
	}
	return out, rows.Err()
}

// analyzeChunk has the sidecar hear a few tracks and stores the results. Only the sidecar
// going away is an error; a file it can't read is stored as failed. A track the sidecar had
// trouble with itself (it says retry, or the error is transient) isn't stored: it's counted in
// retry and tried again next run.
func (s *Service) analyzeChunk(ctx context.Context, chunk []pending) (analysed, failed, retry int, err error) {
	paths := make([]string, len(chunk))
	for j, p := range chunk {
		paths[j] = p.path
	}
	version, results, err := s.Client.DJAnalyze(ctx, paths)
	if err != nil {
		if _, herr := s.Client.Health(ctx); herr != nil || len(chunk) == 1 {
			if len(chunk) == 1 && herr == nil {
				if transient(err.Error()) {
					return 0, 0, 1, nil
				}
				s.storeFailure(ctx, chunk[0], version, err.Error())
				return 0, 1, 0, nil
			}
			return 0, 0, 0, fmt.Errorf("%w: %v", ErrUnavailable, err)
		}
		for _, p := range chunk { // one bad file can fail a batch: try them one by one
			a, f, r, err := s.analyzeChunk(ctx, []pending{p})
			if err != nil {
				return analysed, failed, retry, err
			}
			analysed, failed, retry = analysed+a, failed+f, retry+r
		}
		return analysed, failed, retry, nil
	}
	for j, raw := range results {
		if j >= len(chunk) {
			break
		}
		var r Result
		if err := json.Unmarshal(raw, &r); err != nil {
			r.Error = "unreadable analysis"
		}
		if r.Retry || (r.Error != "" && transient(r.Error)) {
			retry++
			continue
		}
		if r.Error != "" || r.BPM <= 0 {
			s.storeFailure(ctx, chunk[j], version, nonEmpty(r.Error, "no beat found"))
			failed++
			continue
		}
		if err := s.store(ctx, chunk[j], version, r); err != nil {
			return analysed, failed, retry, err
		}
		analysed++
	}
	return analysed, failed, retry, nil
}

// Result is the sidecar's analysis of one track (soundprint/dj.py).
type Result struct {
	Path          string    `json:"path"`
	Error         string    `json:"error"`
	Retry         bool      `json:"retry"` // Soundprint's trouble, not the file's: try again later
	BPM           float64   `json:"bpm"`
	BPMConfidence float64   `json:"bpmConfidence"`
	BeatGrid      BeatGrid  `json:"beatGrid"`
	Key           string    `json:"key"`
	Camelot       string    `json:"camelot"`
	KeyConfidence float64   `json:"keyConfidence"`
	Energy        *float64  `json:"energy"`
	EnergyCurve   []float32 `json:"energyCurve"`
	Sections      []Section `json:"sections"`
	Vocals        []Span    `json:"vocals"`
	CuePoints     []Point   `json:"cuePoints"`
}

type BeatGrid struct {
	FirstBeatMs     float64        `json:"firstBeatMs"`
	FirstDownbeatMs float64        `json:"firstDownbeatMs"`
	BeatsPerBar     int            `json:"beatsPerBar"`
	Segments        []TempoSegment `json:"segments"`
}

type TempoSegment struct {
	StartMs int64   `json:"startMs"`
	BPM     float64 `json:"bpm"`
}

type Section struct {
	StartMs int64  `json:"startMs"`
	EndMs   int64  `json:"endMs"`
	Kind    string `json:"kind"`
	Bars    int    `json:"bars"`
}

type Span struct {
	StartMs int64 `json:"startMs"`
	EndMs   int64 `json:"endMs"`
}

type Point struct {
	Ms   int64  `json:"ms"`
	Kind string `json:"kind"`
}

func (s *Service) store(ctx context.Context, p pending, version string, r Result) error {
	grid, _ := json.Marshal(r.BeatGrid)
	secs, _ := json.Marshal(nonNil(r.Sections))
	voc, _ := json.Marshal(nonNil(r.Vocals))
	cues, _ := json.Marshal(nonNil(r.CuePoints))
	_, err := s.DB.ExecContext(ctx, `INSERT INTO dj_analysis(item_id, file_id, version, bpm, bpm_confidence, beat_grid, musical_key, camelot,
			key_confidence, energy, energy_curve, sections, vocals, cue_points) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT(item_id) DO UPDATE SET file_id = excluded.file_id, version = excluded.version, bpm = excluded.bpm,
			bpm_confidence = excluded.bpm_confidence, beat_grid = excluded.beat_grid, musical_key = excluded.musical_key,
			camelot = excluded.camelot, key_confidence = excluded.key_confidence, energy = excluded.energy,
			energy_curve = excluded.energy_curve, sections = excluded.sections, vocals = excluded.vocals,
			cue_points = excluded.cue_points, error = NULL, analyzed_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')`,
		p.itemID, p.fileID, version, r.BPM, r.BPMConfidence, string(grid), nz(r.Key), nz(r.Camelot), r.KeyConfidence,
		r.Energy, encodeCurve(r.EnergyCurve), string(secs), string(voc), string(cues))
	return err
}

func (s *Service) storeFailure(ctx context.Context, p pending, version, msg string) {
	if version == "" {
		version, _ = s.analysisVersion(ctx)
	}
	s.DB.ExecContext(ctx, `INSERT INTO dj_analysis(item_id, file_id, version, error) VALUES (?, ?, ?, ?)
		ON CONFLICT(item_id) DO UPDATE SET file_id = excluded.file_id, version = excluded.version, error = excluded.error,
			bpm = NULL, beat_grid = NULL, musical_key = NULL, camelot = NULL, energy = NULL, energy_curve = NULL,
			sections = NULL, vocals = NULL, cue_points = NULL, analyzed_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')`,
		p.itemID, p.fileID, version, truncate(msg, 300))
}

// Prioritize puts tracks at the front of the analysis queue: someone wants them now.
func (s *Service) Prioritize(ids []int64) {
	if len(ids) == 0 {
		return
	}
	s.prioMu.Lock()
	seen := map[int64]bool{}
	for _, id := range s.prio {
		seen[id] = true
	}
	for _, id := range ids {
		if !seen[id] && len(s.prio) < 500 {
			s.prio = append(s.prio, id)
			seen[id] = true
		}
	}
	if s.wake == nil {
		s.wake = make(chan struct{}, 1)
	}
	wake := s.wake
	s.prioMu.Unlock()
	select {
	case wake <- struct{}{}:
	default:
	}
}

// RunPriority analyses prioritized tracks one at a time, until ctx ends.
func (s *Service) RunPriority(ctx context.Context) {
	s.prioMu.Lock()
	if s.wake == nil {
		s.wake = make(chan struct{}, 1)
	}
	wake := s.wake
	s.prioMu.Unlock()
	for {
		select {
		case <-ctx.Done():
			return
		case <-wake:
		}
		for ctx.Err() == nil {
			s.prioMu.Lock()
			if len(s.prio) == 0 {
				s.prioMu.Unlock()
				break
			}
			id := s.prio[0]
			s.prio = s.prio[1:]
			s.prioMu.Unlock()
			if !s.Analysing() {
				continue
			}
			version, err := s.analysisVersion(ctx)
			if err != nil {
				continue
			}
			todo, err := s.pendingTracks(ctx, version, []int64{id})
			if err != nil || len(todo) == 0 {
				continue
			}
			if _, _, _, err := s.analyzeChunk(ctx, todo); err != nil {
				slog.Warn("dj priority analysis", "item", id, "err", err)
			}
			s.forgetEnergies()
		}
	}
}

// DeleteAnalysis removes every track's DJ analysis (people's cues stay).
func (s *Service) DeleteAnalysis(ctx context.Context) error {
	_, err := s.DB.ExecContext(ctx, `DELETE FROM dj_analysis`)
	s.forgetEnergies()
	return err
}

// DeleteCues removes everyone's hot cues, loops and grid nudges.
func (s *Service) DeleteCues(ctx context.Context) error {
	_, err := s.DB.ExecContext(ctx, `DELETE FROM dj_user_cues`)
	return err
}

// EnergyLevel places a raw energy among the library's tracks measured the same way: 0 =
// calmest, 1 = most intense. Raw energies hardly differ across mastered music, so levels compare.
func (s *Service) EnergyLevel(ctx context.Context, raw float64, src energySource) float64 {
	es := s.sortedEnergies(ctx, src)
	if len(es) < 2 {
		return math.Max(0, math.Min(1, raw))
	}
	i := sort.SearchFloat64s(es, raw)
	return float64(i) / float64(len(es)-1)
}

// RawEnergy is EnergyLevel's inverse: the raw energy at a level, for a minimum (atLeast:
// the first track at or above the level) or a maximum (the last at or below it).
func (s *Service) RawEnergy(ctx context.Context, level float64, src energySource, atLeast bool) float64 {
	es := s.sortedEnergies(ctx, src)
	if len(es) < 2 {
		return level
	}
	f := math.Max(0, math.Min(1, level)) * float64(len(es)-1)
	if atLeast {
		f = math.Ceil(f - 1e-9)
	} else {
		f = math.Floor(f + 1e-9)
	}
	return es[int(f)]
}

// energyCalibration maps Soundprint's estimates onto the DJ analysis's scale (raw*a + b),
// matching their 10th and 90th percentiles, so lists sorted by energy mix the two fairly.
func (s *Service) energyCalibration(ctx context.Context) (a, b float64) {
	dj, sp := s.sortedEnergies(ctx, djEnergy), s.sortedEnergies(ctx, spEnergy)
	if len(dj) < 20 || len(sp) < 20 {
		return 1, 0
	}
	q := func(es []float64, f float64) float64 { return es[int(f*float64(len(es)-1))] }
	dl, dh, sl, sh := q(dj, 0.1), q(dj, 0.9), q(sp, 0.1), q(sp, 0.9)
	if sh-sl < 1e-9 {
		return 1, 0
	}
	a = (dh - dl) / (sh - sl)
	return a, dl - sl*a
}

func (s *Service) sortedEnergies(ctx context.Context, src energySource) []float64 {
	s.energyMu.Lock()
	defer s.energyMu.Unlock()
	if s.energies == nil {
		s.energies, s.energyAt = map[energySource][]float64{}, map[energySource]time.Time{}
	}
	if es, ok := s.energies[src]; ok && time.Since(s.energyAt[src]) < 10*time.Minute {
		return es
	}
	q := `SELECT energy FROM dj_analysis WHERE energy IS NOT NULL AND error IS NULL`
	if src == spEnergy {
		q = `SELECT energy FROM soundprint WHERE energy IS NOT NULL AND error IS NULL`
	}
	rows, err := s.DB.QueryContext(ctx, q)
	if err != nil {
		return s.energies[src]
	}
	defer rows.Close()
	es := []float64{}
	for rows.Next() {
		var e float64
		if rows.Scan(&e) == nil {
			es = append(es, e)
		}
	}
	sort.Float64s(es)
	s.energies[src], s.energyAt[src] = es, time.Now()
	return es
}

func (s *Service) forgetEnergies() {
	s.energyMu.Lock()
	s.energies = nil
	s.energyMu.Unlock()
}

func encodeCurve(v []float32) []byte {
	if len(v) == 0 {
		return nil
	}
	b := make([]byte, 4*len(v))
	for i, f := range v {
		binary.LittleEndian.PutUint32(b[4*i:], math.Float32bits(f))
	}
	return b
}

func decodeCurve(b []byte) []float32 {
	out := make([]float32, len(b)/4)
	for i := range out {
		out[i] = math.Float32frombits(binary.LittleEndian.Uint32(b[4*i:]))
	}
	return out
}

func placeholders(n int) string {
	if n <= 0 {
		return ""
	}
	return "?" + strings.Repeat(",?", n-1)
}

func nonNil[T any](v []T) []T {
	if v == nil {
		return []T{}
	}
	return v
}

func nz(s string) any {
	if s == "" {
		return nil
	}
	return s
}

func nonEmpty(s, def string) string {
	if s == "" {
		return def
	}
	return s
}

func truncate(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n]
}
