package dj

import (
	"context"
	"fmt"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"

	"marquee/internal/items"
)

// Genre families group a library's genre tags the way people ask for music ("electronic
// only"): tags are messy, so a family is a set of words, and a tag belongs to every family
// with a word in it ("Synthpop" is pop and electronic; "Deep House" is electronic).
var genreFamilies = []struct {
	id    string
	words []string
}{
	{"electronic", []string{"electronic", "electronica", "electro", "edm", "house", "techno", "trance", "dance", "drum and bass",
		"drum & bass", "drum n bass", "drum'n'bass", "drum 'n' bass", "dnb", "d&b", "jungle", "dubstep", "uk garage", "2-step", "ambient",
		"downtempo", "idm", "breakbeat", "breaks", "big beat", "trip hop", "trip-hop", "chillout", "chill out", "chillwave", "lounge",
		"synthwave", "synthpop", "synth-pop", "electropop", "hardstyle", "minimal", "nu disco", "nu-disco", "future bass", "bass music",
		"glitch", "footwork", "eurodance", "hi-nrg", "club", "rave", "progressive"}},
	{"pop", []string{"pop", "synthpop", "synth-pop", "k-pop", "j-pop", "europop", "dance-pop", "electropop", "indie pop", "power pop",
		"art pop", "dream pop", "bubblegum", "adult contemporary", "schlager", "teen pop", "latin pop"}},
	{"rock", []string{"rock", "punk", "metal", "grunge", "alternative", "indie", "emo", "shoegaze", "post-punk", "new wave", "prog",
		"psychedelic", "britpop", "surf", "rockabilly", "hardcore punk", "garage rock", "stoner"}},
	{"hiphop", []string{"hip hop", "hip-hop", "hiphop", "rap", "trap", "grime", "drill", "boom bap", "gangsta", "g-funk"}},
	{"rnb", []string{"r&b", "rnb", "r'n'b", "rhythm and blues", "soul", "neo soul", "neo-soul", "motown", "gospel", "quiet storm", "new jack swing"}},
	{"disco", []string{"disco", "nu disco", "nu-disco", "funk", "boogie", "p-funk", "go-go"}},
	{"jazz", []string{"jazz", "swing", "bebop", "bossa nova", "fusion", "blues", "big band", "smooth jazz", "acid jazz"}},
	{"classical", []string{"classical", "baroque", "opera", "orchestral", "symphony", "symphonic", "chamber", "choral", "contemporary classical", "minimalism"}},
	{"country", []string{"country", "folk", "americana", "bluegrass", "singer-songwriter", "acoustic", "alt-country"}},
	{"latin", []string{"latin", "reggaeton", "salsa", "bachata", "cumbia", "samba", "bossa nova", "merengue", "tango", "latin pop", "mpb"}},
	{"reggae", []string{"reggae", "dancehall", "dub", "ska", "rocksteady", "roots reggae"}},
	{"world", []string{"world", "afrobeat", "afrobeats", "afro", "african", "highlife", "fado", "flamenco", "celtic", "bollywood", "arabic", "turkish", "balkan"}},
	{"soundtrack", []string{"soundtrack", "score", "film", "video game", "game", "anime", "musical", "ost", "cinematic"}},
}

// familyWords are the families' words as whole-word patterns, built once.
var familyWords = func() map[string][]*regexp.Regexp {
	out := map[string][]*regexp.Regexp{}
	for _, f := range genreFamilies {
		for _, w := range f.words {
			out[f.id] = append(out[f.id], regexp.MustCompile(`(^|[^\pL\pN])`+regexp.QuoteMeta(w)+`($|[^\pL\pN])`))
		}
	}
	return out
}()

// Families are the families a genre tag belongs to, in the families' order.
func Families(tag string) []string {
	t := strings.ToLower(strings.TrimSpace(tag))
	var out []string
	for _, f := range genreFamilies {
		for _, re := range familyWords[f.id] {
			if re.MatchString(t) {
				out = append(out, f.id)
				break
			}
		}
	}
	return out
}

// IsFamily reports whether id is a genre family.
func IsFamily(id string) bool {
	for _, f := range genreFamilies {
		if f.id == id {
			return true
		}
	}
	return false
}

// genreFit is the first of a track's genre tags that the goal wants (by tag or family), or "".
func genreFit(have []string, g Goal) string {
	if t := genreMatch(have, g.Genres); t != "" {
		return t
	}
	for _, h := range have {
		for _, f := range Families(h) {
			for _, w := range g.Families {
				if f == w {
					return h
				}
			}
		}
	}
	return ""
}

// GenreCount is a genre tag and how many tracks have it; FamilyCount a family's.
type GenreCount struct {
	Name     string
	Tracks   int
	Families []string
}

type FamilyCount struct {
	ID     string
	Tracks int
}

type genreCache struct {
	mu   sync.Mutex
	at   map[string]time.Time
	data map[string]genreList
}

type genreList struct {
	families []FamilyCount
	genres   []GenreCount
}

var genresCached = genreCache{at: map[string]time.Time{}, data: map[string]genreList{}}

// Genres lists the genre tags among the tracks the caller can see (most tracks first, up
// to 300) and the families they make up, counting each track once per family.
func (s *Service) Genres(ctx context.Context, acc items.Access) ([]FamilyCount, []GenreCount, error) {
	ac, args := acc.Clause()
	key := ac + fmt.Sprint(args...)
	genresCached.mu.Lock()
	if d, ok := genresCached.data[key]; ok && time.Since(genresCached.at[key]) < 10*time.Minute {
		genresCached.mu.Unlock()
		return d.families, d.genres, nil
	}
	genresCached.mu.Unlock()
	rows, err := s.DB.QueryContext(ctx, `SELECT DISTINCT i.id, t.name FROM items i LEFT JOIN items p ON p.id = i.parent_id
		LEFT JOIN items g ON g.id = i.grandparent_id JOIN item_tags it ON it.item_id IN (i.id, p.id, g.id)
		JOIN tags t ON t.id = it.tag_id AND t.kind = 'genre'
		WHERE i.type = 'track' AND `+ac, args...)
	if err != nil {
		return nil, nil, err
	}
	defer rows.Close()
	perGenre := map[string]int{}
	display := map[string]string{}
	famTracks := map[string]map[int64]bool{}
	for rows.Next() {
		var id int64
		var name string
		if rows.Scan(&id, &name) != nil {
			continue
		}
		k := strings.ToLower(strings.TrimSpace(name))
		if k == "" {
			continue
		}
		perGenre[k]++
		if _, ok := display[k]; !ok {
			display[k] = strings.TrimSpace(name)
		}
		for _, f := range Families(k) {
			if famTracks[f] == nil {
				famTracks[f] = map[int64]bool{}
			}
			famTracks[f][id] = true
		}
	}
	if err := rows.Err(); err != nil {
		return nil, nil, err
	}
	var genres []GenreCount
	for k, n := range perGenre {
		genres = append(genres, GenreCount{Name: display[k], Tracks: n, Families: Families(k)})
	}
	sort.Slice(genres, func(i, j int) bool {
		if genres[i].Tracks != genres[j].Tracks {
			return genres[i].Tracks > genres[j].Tracks
		}
		return genres[i].Name < genres[j].Name
	})
	if len(genres) > 300 {
		genres = genres[:300]
	}
	var fams []FamilyCount
	for _, f := range genreFamilies {
		if n := len(famTracks[f.id]); n > 0 {
			fams = append(fams, FamilyCount{ID: f.id, Tracks: n})
		}
	}
	sort.SliceStable(fams, func(i, j int) bool { return fams[i].Tracks > fams[j].Tracks })
	genresCached.mu.Lock()
	genresCached.data[key], genresCached.at[key] = genreList{fams, genres}, time.Now()
	genresCached.mu.Unlock()
	return fams, genres, nil
}
