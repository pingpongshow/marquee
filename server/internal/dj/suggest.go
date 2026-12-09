package dj

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"math"
	"sort"
	"strconv"
	"strings"

	"marquee/internal/i18n"
	"marquee/internal/items"
)

// Goal is what a set is aiming for (DJ-11), from a preset, a person, or the language model.
type Goal struct {
	// Energy is the 0–1 level wanted next (nil = keep the current one); Direction nudges it:
	// "up", "down" or "steady".
	Energy    *float64
	Direction string
	BPMMin    float64
	BPMMax    float64
	Genres    []string
	// Families are genre families wanted (see Families); with GenresOnly only tracks in the
	// genres or families are suggested, otherwise they're strongly preferred.
	Families   []string
	GenresOnly bool
	YearFrom   int
	YearTo     int
	// Vocals: "any", "fewer" or "more"; KeyChanges: "strict" (compatible keys only),
	// "loose" (energy-boost moves too) or "free".
	Vocals     string
	KeyChanges string
}

// SuggestRequest is what's playing and what the set has had.
type SuggestRequest struct {
	Access items.Access
	// Current is the track playing (or the set's last); 0 = the set hasn't started.
	Current int64
	// Set lists the set's tracks so far (oldest first); Recent tracks from recent sets;
	// Banned tracks the person turned down. None are suggested.
	Set, Recent, Banned []int64
	// Like and Avoid are tracks the person wants more, or less, like this set: suggestions
	// lean towards or away from their sound.
	Like, Avoid []int64
	// KeyShift: the app can play a track a semitone higher or lower to match keys, so such
	// tracks count as in key. CurrentShift is the semitones the current track is played shifted.
	KeyShift     bool
	CurrentShift int
	Goal         Goal
	Count        int
}

// Suggestion is a track to play next and why.
type Suggestion struct {
	Track   Track
	Score   float64
	Reasons []string // in the caller's language
	// KeyShift is the semitones to play it shifted so its key mixes (with KeyShift asked).
	KeyShift int
}

type candidate struct {
	id, artist         int64
	bpm, energy, vocal float64
	camelot            string
	year               int
	genres             []string
	ready              bool
	song               songKey
}

// Suggest ranks what to play after the current track: a tempo close enough to mix (or half
// or double), a compatible key, the energy the goal wants, a similar sound or the habit of
// being played together, and the goal's genres and years. Tracks the app can't play, tracks
// in the set or recent sets, banned tracks and the current artist are left out.
func (s *Service) Suggest(ctx context.Context, r SuggestRequest) ([]Suggestion, error) {
	count := r.Count
	if count <= 0 || count > 50 {
		count = 10
	}
	cands, err := s.candidates(ctx, r.Access)
	if err != nil {
		return nil, err
	}
	byID := make(map[int64]*candidate, len(cands))
	for i := range cands {
		byID[cands[i].id] = &cands[i]
	}
	// Left out: those tracks, and other files of the same songs (a remaster, a compilation's copy).
	skip := map[int64]bool{}
	songs := newSongSet()
	for _, l := range [][]int64{r.Set, r.Recent, r.Banned, {r.Current}} {
		for _, id := range l {
			skip[id] = true
			if c := byID[id]; c != nil {
				songs.add(c.song)
			}
		}
	}
	cur := byID[r.Current]
	recentArtists := map[int64]bool{}
	for i := len(r.Set) - 1; i >= 0 && i >= len(r.Set)-3; i-- {
		if c := byID[r.Set[i]]; c != nil && c.artist != 0 {
			recentArtists[c.artist] = true
		}
	}
	if cur != nil && cur.artist != 0 {
		recentArtists[cur.artist] = true
	}
	// The energy wanted next.
	target := 0.5
	if cur != nil {
		target = cur.energy
	}
	if r.Goal.Energy != nil {
		target = *r.Goal.Energy
	}
	switch r.Goal.Direction {
	case "up":
		target += 0.1
	case "down":
		target -= 0.1
	}
	target = math.Max(0, math.Min(1, target))
	var curVec []float32
	if cur != nil && s.Sound != nil && s.Sound.Index != nil {
		if t := s.Sound.Index.Get(cur.id); t != nil {
			curVec = t.Vec
		}
	}
	// The sounds the person asked for more, or less, of.
	vecs := func(ids []int64) [][]float32 {
		var out [][]float32
		if s.Sound == nil || s.Sound.Index == nil {
			return out
		}
		for _, id := range ids {
			if t := s.Sound.Index.Get(id); t != nil {
				out = append(out, t.Vec)
			}
		}
		return out
	}
	likeVecs, avoidVecs := vecs(r.Like), vecs(r.Avoid)
	closest := func(v []float32, to [][]float32) float64 {
		best := 0.0
		for _, w := range to {
			if len(w) == len(v) {
				best = math.Max(best, cosine(v, w))
			}
		}
		return best
	}
	// The current track's key as heard.
	curKey := ""
	if cur != nil {
		curKey = shiftCamelot(cur.camelot, r.CurrentShift)
	}
	type scored struct {
		c       *candidate
		score   float64
		reasons []reason
		shift   int
	}
	var out []scored
	for i := range cands {
		c := &cands[i]
		if skip[c.id] || c.bpm <= 0 || songs.has(c.song) {
			continue
		}
		if r.Goal.BPMMin > 0 && c.bpm < r.Goal.BPMMin || r.Goal.BPMMax > 0 && c.bpm > r.Goal.BPMMax {
			continue
		}
		wantsGenre := len(r.Goal.Genres) > 0 || len(r.Goal.Families) > 0
		fit := ""
		if wantsGenre {
			fit = genreFit(c.genres, r.Goal)
			if fit == "" && r.Goal.GenresOnly {
				continue
			}
		}
		var score float64
		var why []reason
		shift := 0
		// Tempo (25 %).
		if cur != nil && cur.bpm > 0 {
			change, ok := tempoChange(cur.bpm, c.bpm)
			if !ok {
				continue // too far to mix smoothly
			}
			score += 0.25 * (1 - math.Abs(change)/0.06)
			why = append(why, tempoReason(change))
		} else {
			score += 0.15
		}
		// Key (20 %).
		if cur != nil && curKey != "" && c.camelot != "" {
			k, kr := keyMatch(curKey, c.camelot, r.Goal.KeyChanges)
			// A semitone up or down, when that makes it mix (it costs a little: the sound changes).
			if r.KeyShift && k < 0.85 {
				for _, sh := range []int{1, -1} {
					shifted := shiftCamelot(c.camelot, sh)
					if ks, _ := keyMatch(curKey, shifted, r.Goal.KeyChanges); ks >= 0.85 && ks-0.15 > k {
						k, shift = ks-0.15, sh
						if sh > 0 {
							kr = reason{key: i18n.K("In key a semitone up ({key})"), args: []any{"key", shifted}}
						} else {
							kr = reason{key: i18n.K("In key a semitone down ({key})"), args: []any{"key", shifted}}
						}
						break
					}
				}
			}
			if k < 0 {
				continue
			}
			score += 0.2 * k
			if kr.key != "" {
				why = append(why, kr)
			}
		} else {
			score += 0.08
		}
		// Energy (20 %).
		de := c.energy - target
		score += 0.2 * math.Max(0, 1-math.Abs(de)/0.3)
		if cur != nil {
			switch d := c.energy - cur.energy; {
			case d > 0.08:
				why = append(why, reason{key: i18n.K("Lifts the energy")})
			case d < -0.08:
				why = append(why, reason{key: i18n.K("Brings the energy down")})
			default:
				why = append(why, reason{key: i18n.K("Keeps the energy")})
			}
		}
		// Sound and habit (25 %).
		if curVec != nil {
			if t := s.Sound.Index.Get(c.id); t != nil && len(t.Vec) == len(curVec) {
				sim := cosine(curVec, t.Vec)
				score += 0.2 * math.Max(0, (sim-0.5)/0.5)
				if sim > 0.85 {
					why = append(why, reason{key: i18n.K("Sounds alike")})
				}
			}
			if s.Sound != nil {
				if cp := s.Sound.CoPlay(cur.id, c.id); cp > 0 {
					score += 0.05 * math.Min(1, cp)
					why = append(why, reason{key: i18n.K("Often played together")})
				}
			}
		}
		// More, or less, like what the person asked for.
		if len(likeVecs) > 0 || len(avoidVecs) > 0 {
			if t := s.Sound.Index.Get(c.id); t != nil {
				if sim := closest(t.Vec, likeVecs); sim > 0.5 {
					score += 0.15 * (sim - 0.5) / 0.5
					if sim > 0.85 {
						why = append(why, reason{key: i18n.K("Like the tracks you asked for more of")})
					}
				}
				if sim := closest(t.Vec, avoidVecs); sim > 0.6 {
					score -= 0.2 * (sim - 0.6) / 0.4
				}
			}
		}
		// The goal (10 %), and a nudge to fully analysed tracks (their beat grids are exact).
		// Genres: a strong lean when they're preferred (with Only, the rest are left out above).
		if wantsGenre {
			if fit != "" {
				score += 0.12
				why = append(why, reason{key: i18n.K("Fits {genre}"), args: []any{"genre", fit}})
			} else {
				score -= 0.12
			}
		}
		if r.Goal.YearFrom > 0 || r.Goal.YearTo > 0 {
			if c.year > 0 && (r.Goal.YearFrom == 0 || c.year >= r.Goal.YearFrom) && (r.Goal.YearTo == 0 || c.year <= r.Goal.YearTo) {
				score += 0.04
			} else {
				score -= 0.05
			}
		}
		switch r.Goal.Vocals {
		case "fewer":
			score -= 0.05 * c.vocal
		case "more":
			score += 0.05 * c.vocal
		}
		if c.ready {
			score += 0.03
		}
		if recentArtists[c.artist] {
			score -= 0.3
		}
		out = append(out, scored{c, score, why, shift})
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].score > out[j].score })
	if len(out) > count {
		out = out[:count]
	}
	ids := make([]int64, len(out))
	for i, o := range out {
		ids[i] = o.c.id
	}
	tracks, _, err := s.List(ctx, Query{Access: r.Access, IDs: ids, Limit: len(ids) + 1})
	if err != nil {
		return nil, err
	}
	byTrack := map[int64]Track{}
	for _, t := range tracks {
		byTrack[t.ID] = t
	}
	res := make([]Suggestion, 0, len(out))
	for _, o := range out {
		t, ok := byTrack[o.c.id]
		if !ok {
			continue
		}
		reasons := make([]string, 0, len(o.reasons))
		for _, rr := range o.reasons {
			reasons = append(reasons, i18n.T(ctx, rr.key, rr.args...))
		}
		res = append(res, Suggestion{Track: t, Score: math.Round(o.score*1000) / 1000, Reasons: reasons, KeyShift: o.shift})
	}
	return res, nil
}

type reason struct {
	key  string
	args []any
}

// candidates are the tracks the caller can see and the app can play, with what scoring
// needs (energies as 0–1 levels).
func (s *Service) candidates(ctx context.Context, acc items.Access) ([]candidate, error) {
	ac, args := acc.Clause()
	rows, err := s.DB.QueryContext(ctx, `SELECT i.id, COALESCE(i.grandparent_id, 0), i.title, COALESCE(NULLIF(i.artist_credit, ''), g.title, ''),
			COALESCE(CASE WHEN d.file_id = f.id AND d.error IS NULL THEN d.bpm END, sp.bpm, 0),
			CASE WHEN d.file_id = f.id AND d.error IS NULL THEN d.energy END, COALESCE(sp.energy, 0),
			COALESCE(CASE WHEN d.file_id = f.id AND d.error IS NULL THEN d.camelot END, ''),
			COALESCE(sp.musical_key, ''), COALESCE(sp.mode, ''), COALESCE(d.vocals, ''), COALESCE(i.duration_ms, f.duration_ms, 0),
			COALESCE(i.year, p.year, 0), d.file_id = f.id AND d.error IS NULL,
			COALESCE((SELECT group_concat(t.name, char(31)) FROM item_tags it JOIN tags t ON t.id = it.tag_id
				WHERE t.kind = 'genre' AND it.item_id IN (i.id, p.id, g.id)), '')`+trackFrom+`
		WHERE i.type = 'track' AND `+ac+` AND `+playableSQL, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []candidate
	for rows.Next() {
		var c candidate
		var spKey, spMode, vocals, genres, title, artist string
		var dur int64
		var ready sql.NullBool
		var dE sql.NullFloat64
		var spE float64
		if err := rows.Scan(&c.id, &c.artist, &title, &artist, &c.bpm, &dE, &spE, &c.camelot, &spKey, &spMode, &vocals, &dur, &c.year, &ready, &genres); err != nil {
			return nil, err
		}
		c.ready = ready.Valid && ready.Bool
		c.song = newSongKey(title, artist)
		if !c.ready {
			c.bpm = foldBPM(c.bpm)
			if spKey != "" {
				c.camelot = Camelot(spKey, spMode)
			}
		}
		if dE.Valid {
			c.energy = s.EnergyLevel(ctx, dE.Float64, djEnergy)
		} else {
			c.energy = s.EnergyLevel(ctx, spE, spEnergy)
		}
		if vocals != "" && dur > 0 {
			var spans []Span
			if json.Unmarshal([]byte(vocals), &spans) == nil {
				var sung int64
				for _, v := range spans {
					sung += v.EndMs - v.StartMs
				}
				c.vocal = math.Min(1, float64(sung)/float64(dur))
			}
		}
		if genres != "" {
			c.genres = strings.Split(genres, "\x1f")
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

// tempoChange is how much faster (or, negative, slower) the next track is (−0.06…0.06),
// counting half and double time; ok=false when it's further than that to mix smoothly.
func tempoChange(from, to float64) (float64, bool) {
	best := math.Inf(1)
	for _, m := range []float64{1, 2, 0.5} {
		c := (to*m)/from - 1
		if math.Abs(c) < math.Abs(best) {
			best = c
		}
	}
	return best, math.Abs(best) <= 0.06
}

func tempoReason(change float64) reason {
	pct := int(math.Round(change * 100))
	switch {
	case pct == 0:
		return reason{key: i18n.K("Same tempo")}
	case pct > 0:
		return reason{key: i18n.K("+{percent}% tempo"), args: []any{"percent", strconv.Itoa(pct)}}
	default:
		return reason{key: i18n.K("{percent}% tempo"), args: []any{"percent", "−" + strconv.Itoa(-pct)}}
	}
}

// keyMatch scores how well two Camelot keys mix: the same key, one step round the wheel,
// or the relative major or minor mix; with loose key changes an energy boost (two steps up,
// or seven: a semitone) does too. Returns −1 when the key clashes under strict changes.
func keyMatch(a, b, rule string) (float64, reason) {
	na, la, ok1 := parseCamelot(a)
	nb, lb, ok2 := parseCamelot(b)
	if !ok1 || !ok2 {
		return 0.4, reason{}
	}
	step := ((nb-na)%12 + 12) % 12
	switch {
	case na == nb && la == lb:
		return 1, reason{key: i18n.K("Same key ({key})"), args: []any{"key", b}}
	case la == lb && (step == 1 || step == 11):
		return 0.9, reason{key: i18n.K("In key ({key})"), args: []any{"key", b}}
	case na == nb:
		return 0.85, reason{key: i18n.K("Relative key ({key})"), args: []any{"key", b}}
	}
	if rule == "free" {
		return 0.3, reason{}
	}
	if rule == "loose" && la == lb && (step == 2 || step == 7) {
		return 0.6, reason{key: i18n.K("Energy boost key ({key})"), args: []any{"key", b}}
	}
	if rule == "strict" {
		return -1, reason{}
	}
	return 0.1, reason{}
}

// shiftCamelot is the key `semitones` higher (+) or lower (−): seven steps round the wheel
// per semitone, the letter kept.
func shiftCamelot(code string, semitones int) string {
	n, l, ok := parseCamelot(code)
	if !ok || semitones == 0 {
		return code
	}
	m := ((n-1+7*semitones)%12+12)%12 + 1
	return strconv.Itoa(m) + string(l)
}

func parseCamelot(s string) (int, byte, bool) {
	if len(s) < 2 {
		return 0, 0, false
	}
	n, err := strconv.Atoi(s[:len(s)-1])
	l := s[len(s)-1]
	if err != nil || n < 1 || n > 12 || (l != 'A' && l != 'B') {
		return 0, 0, false
	}
	return n, l, true
}

func genreMatch(have, want []string) string {
	for _, w := range want {
		for _, h := range have {
			if strings.EqualFold(h, w) || strings.Contains(strings.ToLower(h), strings.ToLower(w)) {
				return h
			}
		}
	}
	return ""
}

func cosine(a, b []float32) float64 {
	var d, na, nb float64
	for i := range a {
		d += float64(a[i]) * float64(b[i])
		na += float64(a[i]) * float64(a[i])
		nb += float64(b[i]) * float64(b[i])
	}
	if na == 0 || nb == 0 {
		return 0
	}
	return d / math.Sqrt(na*nb)
}

// String is a short English summary of a goal, for logs.
func (g Goal) String() string {
	return fmt.Sprintf("energy=%v dir=%s bpm=%v–%v genres=%v families=%v only=%v years=%d–%d", g.Energy, g.Direction, g.BPMMin, g.BPMMax,
		g.Genres, g.Families, g.GenresOnly, g.YearFrom, g.YearTo)
}
