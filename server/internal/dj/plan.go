package dj

import (
	"context"
	"errors"
	"fmt"
	"math"
	"slices"
	"sort"
	"strings"

	"marquee/internal/i18n"
	"marquee/internal/items"
)

// ErrAIUnavailable: the AI service is off or isn't answering.
var ErrAIUnavailable = errors.New(i18n.K("The AI service isn't available"))

// Plan is a set's goals worked out from what a person asked for (DJ-11).
type Plan struct {
	// Arc is the energy (0–1) wanted at points through the set, by minute.
	Arc             []ArcPoint
	DurationMinutes int
	Goal            Goal
	// Explanation says how the request was understood, in the person's language.
	Explanation string
}

type ArcPoint struct {
	Minute int     `json:"minute"`
	Energy float64 `json:"energy"`
}

// PlanRequest is the request and where the set is.
type PlanRequest struct {
	Access items.Access
	Text   string
	// PlayedMinutes is how long the set has been playing; Set its tracks so far.
	PlayedMinutes int
	Set           []int64
}

// languageNames are the apps' languages by tag, in English, for telling the model which
// language to write in (its instructions stay in English).
var languageNames = map[string]string{"de": "German", "es": "Spanish", "fr": "French", "it": "Italian", "nl": "Dutch",
	"pl": "Polish", "pt-BR": "Brazilian Portuguese", "ru": "Russian", "uk": "Ukrainian", "ja": "Japanese", "ko": "Korean",
	"fil": "Filipino"}

const planSystem = `You plan DJ sets. Turn the person's request into goals for the set as JSON.
- durationMinutes: how long the set should run (default 60; keep what the set has already played in mind).
- arc: 3 to 8 points {minute, energy}, energy from 0 (calm) to 1 (peak), covering minute 0 to durationMinutes. "Warm-up" starts low and rises slowly; "peak time" stays high; "cool down" falls.
- bpmMin, bpmMax: the tempo range (0 when the request doesn't limit it).
- genres: only genres from the library's list below that fit the request (empty when any will do).
- families: broad styles the request names, from: electronic, pop, rock, hiphop, rnb, disco, jazz, classical, country, latin, reggae, world, soundtrack (empty when none).
- genresOnly: true when the request asks for only those genres or styles ("electronic only", "just hip-hop").
- yearFrom, yearTo: the era asked for (0 when none), e.g. "90s" is 1990 to 1999.
- vocals: "any", "fewer" or "more".
- keyChanges: "strict" for smooth harmonic mixing, "loose" to allow energy-boost key changes, "free" when keys don't matter.
- explanation: one or two short sentences telling the person how you understood the request.`

var planSchema = map[string]any{
	"type": "object",
	"properties": map[string]any{
		"durationMinutes": map[string]any{"type": "integer"},
		"arc": map[string]any{"type": "array", "items": map[string]any{"type": "object", "properties": map[string]any{
			"minute": map[string]any{"type": "integer"}, "energy": map[string]any{"type": "number"}}, "required": []string{"minute", "energy"}}},
		"bpmMin":      map[string]any{"type": "number"},
		"bpmMax":      map[string]any{"type": "number"},
		"genres":      map[string]any{"type": "array", "items": map[string]any{"type": "string"}},
		"families":    map[string]any{"type": "array", "items": map[string]any{"type": "string"}},
		"genresOnly":  map[string]any{"type": "boolean"},
		"yearFrom":    map[string]any{"type": "integer"},
		"yearTo":      map[string]any{"type": "integer"},
		"vocals":      map[string]any{"type": "string", "enum": []string{"any", "fewer", "more"}},
		"keyChanges":  map[string]any{"type": "string", "enum": []string{"strict", "loose", "free"}},
		"explanation": map[string]any{"type": "string"},
	},
	"required": []string{"durationMinutes", "arc", "genres", "vocals", "keyChanges", "explanation"},
}

// Plan asks the local language model to turn a request ("start mellow, peak around 11, end
// with classics") into set goals.
func (s *Service) Plan(ctx context.Context, r PlanRequest) (Plan, error) {
	if s.AI == nil || !s.AI.Enabled() {
		return Plan{}, ErrAIUnavailable
	}
	text := strings.TrimSpace(r.Text)
	if len(text) > 500 {
		text = text[:500]
	}
	genres := s.libraryGenres(ctx, r.Access, 60)
	user := fmt.Sprintf("Request: %s\nThe set has played %d minutes (%d tracks).\nGenres in the library: %s",
		text, r.PlayedMinutes, len(r.Set), strings.Join(genres, ", "))
	system := planSystem
	if name := languageNames[i18n.Lang(ctx)]; name != "" {
		system += "\nWrite the \"explanation\" text in " + name + "; keep the JSON keys and the enum values in English."
	}
	var out struct {
		DurationMinutes int        `json:"durationMinutes"`
		Arc             []ArcPoint `json:"arc"`
		BPMMin          float64    `json:"bpmMin"`
		BPMMax          float64    `json:"bpmMax"`
		Genres          []string   `json:"genres"`
		Families        []string   `json:"families"`
		GenresOnly      bool       `json:"genresOnly"`
		YearFrom        int        `json:"yearFrom"`
		YearTo          int        `json:"yearTo"`
		Vocals          string     `json:"vocals"`
		KeyChanges      string     `json:"keyChanges"`
		Explanation     string     `json:"explanation"`
	}
	if err := s.AI.Chat(ctx, system, user, planSchema, &out); err != nil {
		return Plan{}, fmt.Errorf("%w: %v", ErrAIUnavailable, err)
	}
	p := cleanPlan(out.DurationMinutes, out.Arc, out.BPMMin, out.BPMMax, out.Genres, genres, out.YearFrom, out.YearTo,
		out.Vocals, out.KeyChanges, out.Explanation)
	p.Goal.Families, p.Goal.GenresOnly = planFamilies(append(out.Families, out.Genres...)), out.GenresOnly
	if len(p.Goal.Genres) == 0 && len(p.Goal.Families) == 0 {
		p.Goal.GenresOnly = false
	}
	return p, nil
}

// planFamilies keeps the genre family ids among what the model gave ("Electronic" counts).
func planFamilies(names []string) []string {
	var out []string
	for _, n := range names {
		id := strings.ToLower(strings.ReplaceAll(strings.TrimSpace(n), "-", ""))
		if id == "r&b" {
			id = "rnb"
		}
		if IsFamily(id) && !slices.Contains(out, id) {
			out = append(out, id)
		}
	}
	return out
}

// cleanPlan keeps a model's answer in range: a duration of 10 minutes to 8 hours, an arc in
// order within it, tempos of 60–200 BPM, genres the library has, sensible years.
func cleanPlan(dur int, arc []ArcPoint, bpmMin, bpmMax float64, genres, library []string, yearFrom, yearTo int, vocals, keys, explanation string) Plan {
	if dur < 10 || dur > 480 {
		dur = 60
	}
	var a []ArcPoint
	for _, p := range arc {
		if p.Minute >= 0 && p.Minute <= dur && !math.IsNaN(p.Energy) {
			a = append(a, ArcPoint{Minute: p.Minute, Energy: math.Max(0, math.Min(1, p.Energy))})
		}
	}
	sort.SliceStable(a, func(i, j int) bool { return a[i].Minute < a[j].Minute })
	if len(a) == 0 {
		a = []ArcPoint{{0, 0.4}, {dur / 2, 0.7}, {dur, 0.5}}
	}
	if bpmMin < 60 || bpmMin > 200 {
		bpmMin = 0
	}
	if bpmMax < 60 || bpmMax > 200 || (bpmMin > 0 && bpmMax < bpmMin) {
		bpmMax = 0
	}
	have := map[string]string{}
	for _, g := range library {
		have[strings.ToLower(g)] = g
	}
	var gs []string
	for _, g := range genres {
		if v, ok := have[strings.ToLower(strings.TrimSpace(g))]; ok {
			gs = append(gs, v)
		}
	}
	if yearFrom < 1900 || yearFrom > 2100 {
		yearFrom = 0
	}
	if yearTo < 1900 || yearTo > 2100 || (yearFrom > 0 && yearTo < yearFrom) {
		yearTo = 0
	}
	if vocals != "fewer" && vocals != "more" {
		vocals = "any"
	}
	if keys != "strict" && keys != "free" {
		keys = "loose"
	}
	return Plan{Arc: a, DurationMinutes: dur, Explanation: strings.TrimSpace(explanation),
		Goal: Goal{BPMMin: bpmMin, BPMMax: bpmMax, Genres: gs, YearFrom: yearFrom, YearTo: yearTo, Vocals: vocals, KeyChanges: keys}}
}

// EnergyAt is the arc's energy at a minute (straight lines between its points).
func (p Plan) EnergyAt(minute float64) float64 {
	if len(p.Arc) == 0 {
		return 0.5
	}
	if minute <= float64(p.Arc[0].Minute) {
		return p.Arc[0].Energy
	}
	for i := 1; i < len(p.Arc); i++ {
		a, b := p.Arc[i-1], p.Arc[i]
		if minute <= float64(b.Minute) {
			if b.Minute == a.Minute {
				return b.Energy
			}
			f := (minute - float64(a.Minute)) / float64(b.Minute-a.Minute)
			return a.Energy + f*(b.Energy-a.Energy)
		}
	}
	return p.Arc[len(p.Arc)-1].Energy
}

// libraryGenres are the commonest genres among the music the caller can see.
func (s *Service) libraryGenres(ctx context.Context, acc items.Access, n int) []string {
	ac, args := acc.Clause()
	rows, err := s.DB.QueryContext(ctx, `SELECT t.name, COUNT(*) AS c FROM items i LEFT JOIN items p ON p.id = i.parent_id
		LEFT JOIN items g ON g.id = i.grandparent_id JOIN item_tags it ON it.item_id IN (i.id, p.id, g.id)
		JOIN tags t ON t.id = it.tag_id AND t.kind = 'genre'
		WHERE i.type = 'track' AND `+ac+` GROUP BY t.name ORDER BY c DESC LIMIT ?`, append(args, n)...)
	if err != nil {
		return nil
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var name string
		var c int
		if rows.Scan(&name, &c) == nil {
			out = append(out, name)
		}
	}
	return out
}
