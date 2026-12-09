package soundprint

import (
	"context"
	"database/sql"
	"encoding/binary"
	"math"
	"sort"
	"strconv"
	"strings"
	"sync"
	"unicode"
)

// Track is one analysed track in memory.
type Track struct {
	ItemID, AlbumID, ArtistID, LibraryID int64
	Year                                 int
	Vec                                  []float32
	BPM, Energy                          float64
	Key, Mode                            string
	// Copy tells the copies of one recording apart from other tracks: the same song by the
	// same artist on an album and on a compilation (or imported twice) is one song to a
	// listener, so a mix takes only one of them. Empty when there's nothing to compare.
	Copy string
	// DurationMS is the track's length (0 when unknown); Aside marks interludes, live and
	// remixed versions, which stations and mixes leave out unless asked for (see aside.go).
	DurationMS int64
	Aside      Aside
	// Traits is what the track sounds like (nil before its traits analysis); Language is the
	// language it's sung in, from its lyrics ("" when instrumental, unknown or unsure).
	Traits   *Traits
	Language string
}

// CopyKey identifies a recording across its copies: the artist and the title, letters and
// digits only, so "Song (Remastered)" still counts as another song. Empty without both.
func CopyKey(title string, artistID int64) string {
	t := strings.Map(func(r rune) rune {
		if unicode.IsLetter(r) || unicode.IsNumber(r) {
			return unicode.ToLower(r)
		}
		return -1
	}, title)
	if t == "" || artistID == 0 {
		return ""
	}
	return strconv.FormatInt(artistID, 10) + ":" + t
}

// Index holds every analysed track's embedding for fast similarity search (16k tracks of
// 512 floats is ~32 MB; a full scan takes a few milliseconds).
type Index struct {
	mu     sync.RWMutex
	tracks map[int64]*Track
	// rhythm is the analysed tempo and key by track (smart mixes; nil = Soundprint's own).
	rhythm map[int64]Rhythm
}

func NewIndex() *Index { return &Index{tracks: map[int64]*Track{}} }

func encode(v []float32) []byte {
	b := make([]byte, 4*len(v))
	for i, x := range v {
		binary.LittleEndian.PutUint32(b[4*i:], math.Float32bits(x))
	}
	return b
}

func decode(b []byte) []float32 {
	v := make([]float32, len(b)/4)
	for i := range v {
		v[i] = math.Float32frombits(binary.LittleEndian.Uint32(b[4*i:]))
	}
	return v
}

// Load reads every embedding from the database.
func (x *Index) Load(ctx context.Context, db *sql.DB) error {
	rows, err := db.QueryContext(ctx, `SELECT s.item_id, `+trackColumns+`, s.embedding, COALESCE(s.bpm, 0), COALESCE(s.energy, 0),
		COALESCE(s.musical_key, ''), COALESCE(s.mode, ''), COALESCE(s.traits, ''), COALESCE(s.language, '')
		FROM soundprint s JOIN items i ON i.id = s.item_id LEFT JOIN items a ON a.id = i.parent_id WHERE s.embedding IS NOT NULL`)
	if err != nil {
		return err
	}
	defer rows.Close()
	m := map[int64]*Track{}
	for rows.Next() {
		t := &Track{}
		var emb []byte
		var d trackDetails
		var traits string
		dest := append([]any{&t.ItemID}, d.dest(t)...)
		if err := rows.Scan(append(dest, &emb, &t.BPM, &t.Energy, &t.Key, &t.Mode, &traits, &t.Language)...); err != nil {
			return err
		}
		t.Vec = decode(emb)
		d.apply(t)
		t.Traits = parseTraits(traits)
		m[t.ItemID] = t
	}
	x.mu.Lock()
	x.tracks = m
	x.mu.Unlock()
	return rows.Err()
}

// trackColumns are a track's details from the library (items i, its album a), read into
// trackDetails.
const trackColumns = `COALESCE(i.parent_id, 0), COALESCE(i.grandparent_id, 0), i.library_id, COALESCE(i.year, a.year, 0),
	COALESCE(i.title, ''), COALESCE(a.title, ''), COALESCE(i.duration_ms, 0)`

type trackDetails struct{ title, album string }

func (d *trackDetails) dest(t *Track) []any {
	return []any{&t.AlbumID, &t.ArtistID, &t.LibraryID, &t.Year, &d.title, &d.album, &t.DurationMS}
}

func (d *trackDetails) apply(t *Track) {
	t.Copy = CopyKey(d.title, t.ArtistID)
	t.Aside = AsideOf(d.title, d.album, t.DurationMS)
}

func (x *Index) Put(t *Track) {
	x.mu.Lock()
	x.tracks[t.ItemID] = t
	x.mu.Unlock()
}

// update changes a track by replacing it with an edited copy (the old one may be in use by a
// station being built); nothing happens when it isn't in the index.
func (x *Index) update(id int64, edit func(*Track)) {
	x.mu.Lock()
	defer x.mu.Unlock()
	if old := x.tracks[id]; old != nil {
		c := *old
		edit(&c)
		x.tracks[id] = &c
	}
}

func (x *Index) Get(id int64) *Track {
	x.mu.RLock()
	defer x.mu.RUnlock()
	return x.tracks[id]
}

func (x *Index) Len() int {
	x.mu.RLock()
	defer x.mu.RUnlock()
	return len(x.tracks)
}

func dot(a, b []float32) float64 {
	var s float32
	n := min(len(a), len(b))
	for i := 0; i < n; i++ {
		s += a[i] * b[i]
	}
	return float64(s)
}

func normalize(v []float32) []float32 {
	var n float64
	for _, x := range v {
		n += float64(x) * float64(x)
	}
	n = math.Sqrt(n)
	if n == 0 {
		return v
	}
	out := make([]float32, len(v))
	for i, x := range v {
		out[i] = float32(float64(x) / n)
	}
	return out
}

// Mean is the normalized average of tracks' vectors (an album's or artist's sound).
func Mean(ts []*Track) []float32 {
	if len(ts) == 0 {
		return nil
	}
	sum := make([]float32, len(ts[0].Vec))
	for _, t := range ts {
		for i, x := range t.Vec {
			if i < len(sum) {
				sum[i] += x
			}
		}
	}
	return normalize(sum)
}

// Scored is a track and its similarity to a query.
type Scored struct {
	*Track
	Score float64
}

// Filter limits which tracks a query may return.
type Filter func(*Track) bool

// Nearest returns the k most similar tracks to v that pass keep, best first.
func (x *Index) Nearest(v []float32, k int, keep Filter) []Scored {
	if k <= 0 {
		return nil
	}
	x.mu.RLock()
	all := make([]Scored, 0, len(x.tracks))
	for _, t := range x.tracks {
		if keep == nil || keep(t) {
			all = append(all, Scored{t, dot(v, t.Vec)})
		}
	}
	x.mu.RUnlock()
	sort.Slice(all, func(i, j int) bool { return all[i].Score > all[j].Score })
	if len(all) > k {
		all = all[:k]
	}
	return all
}

// Where returns every track passing keep.
func (x *Index) Where(keep Filter) []*Track {
	x.mu.RLock()
	defer x.mu.RUnlock()
	var out []*Track
	for _, t := range x.tracks {
		if keep == nil || keep(t) {
			out = append(out, t)
		}
	}
	// In id order: map order changes every run, and seeded choices over this list (clusters,
	// shuffles) must come out the same for the same seed.
	sort.Slice(out, func(i, j int) bool { return out[i].ItemID < out[j].ItemID })
	return out
}
