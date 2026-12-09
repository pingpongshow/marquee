package dj

import (
	"context"
	"database/sql"
	"encoding/json"
	"math"
	"slices"
	"strings"
	"time"

	"marquee/internal/items"
	"marquee/internal/soundprint"
)

// Smart mixes (MUSIC-9, MUSIC-17): Marquee's own players and mixes use the DJ analysis too,
// with or without the DJ app. Crossfades start a bar line before the sound really ends and
// the next track starts at its first bar with sound; mixes order by the analysed tempo and
// key instead of Soundprint's estimate from an excerpt.

// MixPoints are where a track's sound starts, where a crossfade into the next begins and
// where its sound ends, in milliseconds.
type MixPoints struct {
	ID                       int64
	StartMs, MixOutMs, EndMs int64
}

// MixPoints works out the mix points of the tracks the caller can see that have a current
// analysis, for a crossfade of about seconds.
func (s *Service) MixPoints(ctx context.Context, acc items.Access, ids []int64, seconds int) ([]MixPoints, error) {
	if len(ids) == 0 {
		return nil, nil
	}
	if seconds <= 0 {
		seconds = 6
	}
	ac, args := acc.Clause()
	q := `SELECT i.id, COALESCE(i.duration_ms, f.duration_ms, 0), d.bpm, COALESCE(d.beat_grid, ''), d.energy_curve, COALESCE(d.cue_points, '')` +
		trackFrom + ` WHERE i.type = 'track' AND d.file_id = f.id AND d.error IS NULL AND i.id IN (` + placeholders(len(ids)) + `) AND ` + ac
	all := make([]any, 0, len(ids)+len(args))
	for _, id := range ids {
		all = append(all, id)
	}
	rows, err := s.DB.QueryContext(ctx, q, append(all, args...)...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []MixPoints
	for rows.Next() {
		var id, dur int64
		var bpm sql.NullFloat64
		var grid, cues string
		var curve []byte
		if err := rows.Scan(&id, &dur, &bpm, &grid, &curve, &cues); err != nil {
			return nil, err
		}
		var g BeatGrid
		var cp []Point
		json.Unmarshal([]byte(grid), &g)
		json.Unmarshal([]byte(cues), &cp)
		if p, ok := mixPoints(dur, bpm.Float64, g, decodeCurve(curve), cp, seconds); ok {
			p.ID = id
			out = append(out, p)
		}
	}
	return out, rows.Err()
}

// mixPoints places a crossfade of about seconds: the sound ends at the last bar that isn't
// near-silent (a quiet tail of under a fifth of the track's usual level, or silence, is left
// out, at most 30 seconds of it), the crossfade begins on the bar line at least seconds
// before that, and the track starts at its first bar with sound (when that's in the first
// 15 seconds). ok is false when there's too little to go on.
func mixPoints(dur int64, bpm float64, g BeatGrid, curve []float32, cues []Point, seconds int) (MixPoints, bool) {
	if dur <= 0 || bpm <= 0 || len(curve) < 8 {
		return MixPoints{}, false
	}
	per := g.BeatsPerBar
	if per <= 0 {
		per = 4
	}
	bar := float64(per) * 60000 / bpm
	first := g.FirstDownbeatMs
	barStart := func(k int) float64 { return first + float64(k)*bar }
	// The usual level is the median bar's.
	sorted := slices.Clone(curve)
	slices.Sort(sorted)
	quiet := 0.2 * float64(sorted[len(sorted)/2])
	last := len(curve) - 1
	for last > 0 && float64(curve[last]) < quiet {
		last--
	}
	end := math.Min(float64(dur), barStart(last+1))
	end = math.Max(end, float64(dur)-30000)
	var start float64
	for _, c := range cues {
		if c.Kind == "mix_in" && c.Ms > 0 && c.Ms <= 15000 {
			start = float64(c.Ms)
			break
		}
	}
	fade := float64(seconds) * 1000
	if end-start < 4*fade || end-start < 30000 {
		return MixPoints{}, false // too short to cut into
	}
	// The bar line at or before end - fade (bars counted from the first downbeat).
	k := math.Floor((end - fade - first) / bar)
	out := barStart(int(k))
	if out < start || end-out > fade+bar+1 {
		out = end - fade // no usable grid there
	}
	return MixPoints{StartMs: int64(math.Round(start)), MixOutMs: int64(math.Round(out)), EndMs: int64(math.Round(end))}, true
}

// RunRhythm keeps Soundprint's index told the analysed tempo and key of every track while
// smart mixes are on (and forgets them while they're off), refreshing every few minutes so
// newly analysed tracks join in.
func (s *Service) RunRhythm(ctx context.Context) {
	if s.Sound == nil {
		return
	}
	t := time.NewTicker(5 * time.Minute)
	defer t.Stop()
	for {
		if s.SmartMixes != nil && s.SmartMixes() {
			if m, err := s.rhythms(ctx); err == nil && s.Sound.Index != nil {
				s.Sound.Index.SetRhythm(m)
			}
		} else if s.Sound.Index != nil {
			s.Sound.Index.SetRhythm(nil)
		}
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
	}
}

// rhythms are the analysed tempo and key of each track with a current analysis.
func (s *Service) rhythms(ctx context.Context) (map[int64]soundprint.Rhythm, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT d.item_id, COALESCE(d.bpm, 0), COALESCE(d.musical_key, '') FROM dj_analysis d
		JOIN media_files f ON f.id = d.file_id WHERE d.error IS NULL`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[int64]soundprint.Rhythm{}
	for rows.Next() {
		var id int64
		var bpm float64
		var key string
		if rows.Scan(&id, &bpm, &key) != nil {
			continue
		}
		r := soundprint.Rhythm{BPM: bpm}
		if tonic, mode, ok := strings.Cut(strings.TrimSpace(key), " "); ok {
			r.Key, r.Mode = tonic, strings.ToLower(mode)
		}
		if r.BPM > 0 || r.Key != "" {
			out[id] = r
		}
	}
	return out, rows.Err()
}
