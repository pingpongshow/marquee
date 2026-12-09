package soundprint

import (
	"math"
	"math/rand/v2"
	"sort"
)

// Options shape a generated playlist.
type Options struct {
	Length int
	// Avoid lowers the chance of these tracks (recently played or skipped); 0–1 penalty each.
	Avoid map[int64]float64
	// Exclude never returns these tracks (already queued).
	Exclude map[int64]bool
	// ExcludeCopy never returns another copy of these recordings (Track.Copy): the same song
	// from a second file is the same song to whoever is listening.
	ExcludeCopy map[string]bool
	Keep        Filter
	Rand        *rand.Rand
	// Jitter adds up to this much randomness to each candidate's score (Rand's), so picks
	// vary between runs; 0 keeps Pick deterministic (radios, prompts).
	Jitter float64
	// Boost raises these tracks' scores in Pick (a lyric theme's matches); 0–~0.4 each.
	Boost map[int64]float64
	// Favour raises the listener's favourites (and their favourite albums' and artists'
	// tracks) among the candidates in Flow and Pick, without widening the search the way
	// Boost does (see Service.Favour).
	Favour map[int64]float64
	// PerArtist and PerAlbum cap how many tracks of one artist or album Pick chooses (0 = no
	// cap). When the caps would leave the list short they're raised a step at a time. With
	// either set, Pick's order also keeps an artist's tracks apart. Flow holds an artist to
	// their share of a station the same way: PerArtist, or a tenth of it (at least 3) when unset.
	PerArtist, PerAlbum int
	// Affinity raises tracks like Favour: those played together with the seeds, by artists
	// listeners call similar, that fit a mood (0–~0.3 each).
	Affinity map[int64]float64
	// CoPlay is how strongly two tracks are played together (0–1; nil = not used): in Flow,
	// what's played with the track before lifts the next.
	CoPlay func(a, b int64) float64
	// AllowAside is the asides (interludes, live, remixes) that may play; others are left out.
	AllowAside Aside
	// Languages keeps the list to these languages (see Languages); nil allows any.
	Languages Languages
	// Arc orders Pick's list along an energy arc, with keys and tempos that follow on (mixes
	// and prompts); without it the list is chained by sound alone.
	Arc bool
	// Skipped and Finished are the station's tracks the listener skipped quickly and played
	// through so far: Flow steers away from the sound of the first and towards the second, and
	// holds back the artists they skip (MUSIC-17).
	Skipped, Finished []int64
}

// Steering weights: how far a station's sound moves towards what was played through and
// away from what was skipped, and how much an artist skipped twice is held back.
const (
	steerTowards     = 0.35
	steerAway        = 0.35
	steerArtistAvoid = 0.5
)

// steer moves a station's sound by what the listener skipped and played through, and holds
// back artists skipped twice or more.
func (o *Options) steer(x *Index, anchor []float32) []float32 {
	if len(o.Skipped)+len(o.Finished) == 0 {
		return anchor
	}
	get := func(ids []int64) []*Track {
		var ts []*Track
		for _, id := range ids {
			if t := x.Get(id); t != nil {
				ts = append(ts, t)
			}
		}
		return ts
	}
	skipped, finished := get(o.Skipped), get(o.Finished)
	anchor = BlendVectors([][]float32{anchor, Mean(finished), Mean(skipped)}, []float64{1, steerTowards, -steerAway})
	skips := map[int64]int{}
	for _, t := range skipped {
		if t.ArtistID != 0 {
			skips[t.ArtistID]++
		}
	}
	held := map[int64]bool{}
	for a, n := range skips {
		if n >= 2 {
			held[a] = true
		}
	}
	if len(held) > 0 {
		avoid := make(map[int64]float64, len(o.Avoid))
		for id, w := range o.Avoid {
			avoid[id] = w
		}
		for _, t := range x.Where(func(t *Track) bool { return held[t.ArtistID] }) {
			avoid[t.ItemID] = max(avoid[t.ItemID], steerArtistAvoid)
		}
		o.Avoid = avoid
	}
	return anchor
}

func (o *Options) rng() *rand.Rand {
	if o.Rand == nil {
		o.Rand = rand.New(rand.NewPCG(rand.Uint64(), rand.Uint64()))
	}
	return o.Rand
}

func (o *Options) allowed(t *Track) bool {
	if o.Exclude[t.ItemID] || (t.Copy != "" && o.ExcludeCopy[t.Copy]) || t.Aside&^o.AllowAside != 0 {
		return false
	}
	return o.Keep == nil || o.Keep(t)
}

// Flow builds a radio-style sequence: each next track is close to both the current one and
// the station's sound (anchor), with variety rules (no artist twice within three tracks, no
// album twice within six, no artist more than its share of the station) and a little
// randomness so stations don't repeat.
func (x *Index) Flow(anchor []float32, first *Track, o Options) []*Track {
	if o.Length <= 0 {
		o.Length = 50
	}
	anchor = o.steer(x, anchor)
	pool := x.Nearest(anchor, max(400, o.Length*8), o.allowed)
	used := map[int64]bool{}
	// The spacing penalties alone let an artist back every fourth track, so a station started
	// from an artist (whose sound fills the pool) played mostly that artist. Past their share
	// each more track counts against them, more each time: enough for another artist of that
	// sound to win, not enough to leave the sound once its other artists have played.
	perArtist := o.PerArtist
	if perArtist <= 0 {
		perArtist = max(3, o.Length/10)
	}
	byArtist := map[int64]int{}
	var out []*Track
	if first != nil {
		out = append(out, first)
		used[first.ItemID] = true
		byArtist[first.ArtistID]++
	}
	r := o.rng()
	rh := x.rhythms()
	for len(out) < o.Length {
		var cur []float32
		var prev *Track
		if len(out) > 0 {
			prev = out[len(out)-1]
			cur = prev.Vec
		}
		best, bestScore := -1, math.Inf(-1)
		for i, c := range pool {
			if used[c.ItemID] {
				continue
			}
			s := c.Score
			if cur != nil {
				s = 0.55*dot(cur, c.Vec) + 0.45*c.Score + transitionWeight*(transition(rh, prev, c.Track)-0.5)
				if o.CoPlay != nil {
					s += coplayWeight * o.CoPlay(prev.ItemID, c.ItemID)
				}
			}
			for j := len(out) - 1; j >= 0 && j >= len(out)-6; j-- {
				if out[j].AlbumID == c.AlbumID && c.AlbumID != 0 {
					s -= 0.25
				}
				if j >= len(out)-3 && out[j].ArtistID == c.ArtistID && c.ArtistID != 0 {
					s -= 0.2
				}
			}
			if over := byArtist[c.ArtistID] - perArtist + 1; over > 0 && c.ArtistID != 0 {
				s -= 0.35 * float64(over)
			}
			s -= 0.3 * o.Avoid[c.ItemID]
			s += o.Favour[c.ItemID] + o.Affinity[c.ItemID] - o.Languages.penalty(c.Track)
			s += r.Float64() * 0.04
			if s > bestScore {
				best, bestScore = i, s
			}
		}
		if best < 0 {
			break
		}
		used[pool[best].ItemID] = true
		byArtist[pool[best].ArtistID]++
		out = append(out, pool[best].Track)
	}
	return out
}

// Pick chooses n diverse tracks close to v (maximal marginal relevance), then orders them
// so each flows into the next. Used for Muse prompts and mixes.
func (x *Index) Pick(v []float32, n int, o Options) []*Track {
	poolSize := max(300, n*10)
	if len(o.Boost) > 0 {
		poolSize = max(1000, n*30) // boosted tracks may sit further from the sound
	}
	pool := x.Nearest(v, poolSize, o.allowed)
	if len(o.Boost) > 0 {
		for i := range pool {
			pool[i].Score += o.Boost[pool[i].ItemID]
		}
		sort.SliceStable(pool, func(i, j int) bool { return pool[i].Score > pool[j].Score })
	}
	// Drop the weakest part of the pool: in a small library (or for a prompt few tracks
	// match) the pool reaches tracks that have nothing to do with the request. In a large
	// library the pool is tight and this cuts almost nothing.
	if len(pool) > 5 {
		floor := pool[0].Score - 0.6*(pool[0].Score-pool[len(pool)-1].Score)
		cut := len(pool)
		for cut > 5 && pool[cut-1].Score < floor {
			cut--
		}
		pool = pool[:cut]
	}
	var chosen []*Track
	used := map[int]bool{}
	// The copies of a recording already chosen: the same song twice is a duplicate however
	// many files of it the library holds (MUSIC-17).
	copies := map[string]bool{}
	perArtist, perAlbum := o.PerArtist, o.PerAlbum
	byArtist, byAlbum := map[int64]int{}, map[int64]int{}
	for len(chosen) < n {
		best, bestScore := -1, math.Inf(-1)
		artistFull, albumFull := false, false // some candidate waits on that cap alone
		for i, c := range pool {
			if used[i] || (c.Copy != "" && copies[c.Copy]) {
				continue
			}
			if perArtist > 0 && c.ArtistID != 0 && byArtist[c.ArtistID] >= perArtist {
				artistFull = true
				continue
			}
			if perAlbum > 0 && c.AlbumID != 0 && byAlbum[c.AlbumID] >= perAlbum {
				albumFull = true
				continue
			}
			sim := 0.0
			for _, ch := range chosen {
				sim = math.Max(sim, dot(ch.Vec, c.Vec))
				if ch.ArtistID == c.ArtistID && c.ArtistID != 0 {
					sim = math.Max(sim, 0.97)
				}
			}
			s := 0.75*c.Score - 0.25*sim - 0.3*o.Avoid[c.ItemID] + o.Favour[c.ItemID] + o.Affinity[c.ItemID] - o.Languages.penalty(c.Track)
			if o.Jitter > 0 {
				s += o.Jitter * o.rng().Float64()
			}
			if s > bestScore {
				best, bestScore = i, s
			}
		}
		if best < 0 {
			// Too few artists or albums left for the caps: first one more from an album of an
			// artist with room (keeping the artists varied), then one more by each artist.
			if albumFull {
				perAlbum++
			} else if artistFull {
				perArtist++
			} else {
				break
			}
			continue
		}
		used[best] = true
		if c := pool[best].Copy; c != "" {
			copies[c] = true
		}
		chosen = append(chosen, pool[best].Track)
		byArtist[pool[best].ArtistID]++
		byAlbum[pool[best].AlbumID]++
	}
	apart := o.PerArtist > 0 || o.PerAlbum > 0
	if o.Arc {
		return arcOrder(chosen, v, apart, x.rhythms())
	}
	if apart {
		return orderApart(chosen, v)
	}
	return order(chosen, v)
}

// coplayWeight is how much being played together with the track before lifts the next in Flow.
const coplayWeight = 0.12

// order chains tracks greedily by similarity, starting from the one closest to v (the
// prompt or mix centre) so the strongest match plays first.
func order(ts []*Track, v []float32) []*Track {
	return chain(ts, v, false)
}

// orderApart is order without an artist twice in a row (as far as the artists allow): an
// artist's tracks sound most alike, so plain chaining plays them back to back.
func orderApart(ts []*Track, v []float32) []*Track {
	return chain(ts, v, true)
}

func chain(ts []*Track, v []float32, apart bool) []*Track {
	if len(ts) < 3 {
		return ts
	}
	var out []*Track
	left := append([]*Track{}, ts...)
	ref := v
	for len(left) > 0 {
		var cnt map[int64]int
		if apart {
			cnt = map[int64]int{}
			for _, t := range left {
				if t.ArtistID != 0 {
					cnt[t.ArtistID]++
				}
			}
		}
		bi, fit := 0, -1
		for i, t := range left {
			if dot(ref, t.Vec) > dot(ref, left[bi].Vec) {
				bi = i
			}
			if apart && (len(out) == 0 || t.ArtistID != out[len(out)-1].ArtistID || t.ArtistID == 0) &&
				spaced(cnt, len(left)-1, t.ArtistID) && (fit < 0 || dot(ref, t.Vec) > dot(ref, left[fit].Vec)) {
				fit = i
			}
		}
		if fit >= 0 {
			bi = fit
		}
		out = append(out, left[bi])
		ref = left[bi].Vec
		left = append(left[:bi], left[bi+1:]...)
	}
	return out
}

// spaced reports whether, after a track by artist a, the rest tracks left (by artist,
// counts including that track) can still be ordered with no artist twice in a row.
func spaced(cnt map[int64]int, rest int, a int64) bool {
	for b, c := range cnt {
		if b == a {
			if c-1 > rest/2 {
				return false
			}
		} else if c > (rest+1)/2 {
			return false
		}
	}
	return true
}

// Journey travels from one track to another through tracks that sit between them in
// sound (Sound Journey).
func (x *Index) Journey(from, to *Track, n int, o Options) []*Track {
	if n < 3 {
		n = 3
	}
	out := []*Track{from}
	used := map[int64]bool{from.ItemID: true, to.ItemID: true}
	for i := 1; i < n-1; i++ {
		t := float32(i) / float32(n-1)
		p := make([]float32, len(from.Vec))
		for j := range p {
			p[j] = (1-t)*from.Vec[j] + t*to.Vec[j]
		}
		p = normalize(p)
		prev := out[len(out)-1]
		for _, c := range x.Nearest(p, 60, o.allowed) {
			if used[c.ItemID] || (c.ArtistID == prev.ArtistID && c.ArtistID != 0) {
				continue
			}
			used[c.ItemID] = true
			out = append(out, c.Track)
			break
		}
	}
	return append(out, to)
}

// Similar returns tracks that sound like t, skipping its own album.
func (x *Index) Similar(t *Track, n int, keep Filter) []*Track {
	var out []*Track
	perArtist := map[int64]int{}
	for _, c := range x.Nearest(t.Vec, n*6, keep) {
		if c.ItemID == t.ItemID || (c.AlbumID == t.AlbumID && t.AlbumID != 0) || perArtist[c.ArtistID] >= 2 {
			continue
		}
		perArtist[c.ArtistID]++
		out = append(out, c.Track)
		if len(out) == n {
			break
		}
	}
	return out
}

// Group is an album's or artist's averaged sound.
type Group struct {
	ID    int64
	Vec   []float32
	Score float64
}

// SimilarGroups ranks albums (byAlbum) or artists by how close their average sound is to v.
func (x *Index) SimilarGroups(v []float32, byAlbum bool, exclude int64, n int, keep Filter) []Group {
	if n <= 0 {
		return nil
	}
	members := map[int64][]*Track{}
	for _, t := range x.Where(func(t *Track) bool { return keep == nil || keep(t) }) {
		id := t.ArtistID
		if byAlbum {
			id = t.AlbumID
		}
		if id != 0 && id != exclude {
			members[id] = append(members[id], t)
		}
	}
	out := make([]Group, 0, len(members))
	for id, ts := range members {
		m := Mean(ts)
		out = append(out, Group{ID: id, Vec: m, Score: dot(v, m)})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Score > out[j].Score })
	if len(out) > n {
		out = out[:n]
	}
	return out
}

// Clusters splits a listener's tracks into k taste groups (k-means on embeddings) and
// returns each group's centre, biggest group first. Used for daily mixes.
func Clusters(ts []*Track, k int, r *rand.Rand) [][]float32 {
	if len(ts) == 0 || k <= 0 {
		return nil
	}
	k = min(k, len(ts))
	// k-means++ starts: the first centre at random, each next one far from those chosen
	// (picked with probability by squared distance). Random starts could land two centres in
	// one taste and merge two others, so a mix spanned two genres and a third went missing.
	centres := make([][]float32, 0, k)
	centres = append(centres, ts[r.IntN(len(ts))].Vec)
	dist := make([]float64, len(ts))
	for len(centres) < k {
		total := 0.0
		for i, t := range ts {
			d := math.Inf(1)
			for _, c := range centres {
				d = math.Min(d, 1-dot(t.Vec, c))
			}
			d = math.Max(d, 0)
			dist[i] = d * d
			total += dist[i]
		}
		if total == 0 {
			centres = append(centres, ts[r.IntN(len(ts))].Vec)
			continue
		}
		pick, at := r.Float64()*total, len(ts)-1
		for i, d := range dist {
			if pick -= d; pick <= 0 {
				at = i
				break
			}
		}
		centres = append(centres, ts[at].Vec)
	}
	assign := make([]int, len(ts))
	for iter := 0; iter < 12; iter++ {
		for i, t := range ts {
			best := 0
			for c := range centres {
				if dot(t.Vec, centres[c]) > dot(t.Vec, centres[best]) {
					best = c
				}
			}
			assign[i] = best
		}
		for c := range centres {
			var members []*Track
			for i, t := range ts {
				if assign[i] == c {
					members = append(members, t)
				}
			}
			if len(members) > 0 {
				centres[c] = Mean(members)
			}
		}
	}
	size := make([]int, k)
	for _, a := range assign {
		size[a]++
	}
	idx := make([]int, k)
	for i := range idx {
		idx[i] = i
	}
	sort.Slice(idx, func(a, b int) bool { return size[idx[a]] > size[idx[b]] })
	out := make([][]float32, 0, k)
	for _, i := range idx {
		if size[i] > 0 {
			out = append(out, centres[i])
		}
	}
	return out
}
