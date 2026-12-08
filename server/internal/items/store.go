// Package items reads the metadata tree for browsing APIs.
package items

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"

	"marquee/internal/i18n"
)

var ErrNotFound = errors.New(i18n.K("item not found"))

type Summary struct {
	ID, LibraryID                 int64
	Type, Title, OriginalTitle    string
	Year, Index, AbsIndex, Disc   int
	ParentID, GrandparentID       int64
	ParentTitle, GrandparentTitle string
	ArtistCredit                  string
	ChildCount, LeafCount         int
	DurationMS                    int64
	ReleaseDate                   string
	Available                     bool
	MatchState                    string
	AddedAt                       time.Time
	Poster, Backdrop, Thumb, Logo int64 // selected artwork ids (0 = none)
	// The requesting user's watch state.
	ViewOffsetMS  int64
	ViewCount     int
	LastViewedAt  string
	WatchedLeaves int
	UserRating    float64 // 0 = not rated
	Watchlisted   bool
	Favorite      bool   // the person's favourite (the heart)
	Disliked      bool   // the person's thumbs down (a song, film or show)
	Liked         bool   // the person's thumbs up (USER-21)
	ExtraType     string // trailer, featurette… ("" for main content)
	ReleaseType   string // albums: album, ep, single, compilation, live… ("" = unknown)
	Audio         AudioFormat
	// Everyone's ratings combined (USER-17); count 0 = nobody rated it.
	CommunityRating float64
	CommunityCount  int
	// Reason is why a Home suggestion row picked it ("Because you loved Heat"); "" elsewhere.
	Reason string
}

// AudioFormat describes a track's file, for showing its quality (e.g. FLAC 24/96).
type AudioFormat struct {
	Codec                                    string
	BitrateKbps, SampleRate, BitDepth, Chans int
}

func parseAudioFormat(v string) AudioFormat {
	if v == "" {
		return AudioFormat{}
	}
	p := strings.Split(v, "|")
	if len(p) != 5 {
		return AudioFormat{}
	}
	n := func(x string) int { i, _ := strconv.Atoi(x); return i }
	return AudioFormat{Codec: p[0], BitrateKbps: n(p[1]), SampleRate: n(p[2]), BitDepth: n(p[3]), Chans: n(p[4])}
}

type Detail struct {
	Summary
	Plot, Tagline, ContentRating, Studio string
	AudienceRating                       float64
	IMDbRating                           float64
	IMDbVotes, RTCritic, Metacritic      int
	AniListScore                         int
	Genres                               []string
	Styles, Moods, Countries             []string // music styles and moods; countries of production
	Credits                              []Credit
	LockedFields                         []string
	ExternalIDs                          map[string]string
	Versions                             []Version
	Chapters                             []Chapter
}

type Version struct {
	ID    int64
	Label string
	Files []File
}

type File struct {
	ID                                               int64
	Path                                             string
	Size, DurationMS                                 int64
	Container, VideoCodec, AudioCodec, HDRFormat     string
	BitrateKbps, Width, Height, DVProfile, PartIndex int
	Available                                        bool
	Streams                                          []Stream
	// Problems are what Library Health found wrong with the file (details for admins only).
	Problems []Problem
}

// Problem is something Library Health found wrong with a file: the check that lists it
// (unplayable, frameTiming) and why.
type Problem struct {
	Check, Detail string
}

type Stream struct {
	ID                                                      int64
	Kind, Codec, Profile, Language, Title, ChannelLayout    string
	Default, Forced, HearingImpaired, External              bool
	LanguageDetected                                        bool // heard by Soundprint, not read from the file (PLAY-19)
	Channels, SampleRate, BitrateKbps, Width, Height, Depth int
	FrameRate                                               float64
}

type Credit struct {
	PersonID              int64
	Name, Role, Character string
	HasPhoto              bool
}

type Chapter struct {
	Title          string
	StartMS, EndMS int64
}

type Store struct {
	db *sql.DB
	// Learn turns on learning from abandoned and low-rated titles in recommendations
	// (nil = off).
	Learn func() bool

	kwMu  sync.Mutex
	kwSet map[string]bool // VideoKeywords' cache
	kwAt  time.Time
}

func NewStore(db *sql.DB) *Store { return &Store{db: db} }

// TopLevelType is the type listed by default for a library type.
func TopLevelType(libraryType string) string {
	switch libraryType {
	case "movies":
		return "movie"
	case "shows", "anime":
		return "show"
	case "music":
		return "artist"
	default:
		return "video"
	}
}

var sorts = map[string]string{
	"title":     "i.sort_title COLLATE NOCASE, i.year",
	"-title":    "i.sort_title COLLATE NOCASE DESC, i.year DESC",
	"added":     "i.added_at, i.id",
	"-added":    "i.added_at DESC, i.id DESC",
	"year":      "i.year, i.sort_title COLLATE NOCASE",
	"-year":     "i.year DESC, i.sort_title COLLATE NOCASE",
	"released":  "COALESCE(i.originally_available_at, i.year), i.sort_title",
	"-released": "COALESCE(i.originally_available_at, i.year) DESC, i.sort_title",
	"rating":    "COALESCE(i.audience_rating, i.critic_rating, 0), i.sort_title COLLATE NOCASE",
	"-rating":   "COALESCE(i.audience_rating, i.critic_rating, 0) DESC, i.sort_title COLLATE NOCASE",
	"duration":  "COALESCE(i.duration_ms, 0), i.sort_title COLLATE NOCASE",
	"-duration": "COALESCE(i.duration_ms, 0) DESC, i.sort_title COLLATE NOCASE",
	"-viewed":   "(SELECT MAX(x.last_viewed_at) FROM user_item_state x JOIN items l ON l.id = x.item_id WHERE x.user_id = %UID% AND (l.id = i.id OR l.parent_id = i.id OR l.grandparent_id = i.id)) DESC NULLS LAST, i.sort_title COLLATE NOCASE",
	"random":    "random()",
	// The person's own rating (favourites first), unrated last.
	"-myRating": "(SELECT rating FROM user_item_state WHERE user_id = %UID% AND item_id = i.id) DESC NULLS LAST, i.sort_title COLLATE NOCASE",
	"myRating":  "(SELECT rating FROM user_item_state WHERE user_id = %UID% AND item_id = i.id) NULLS LAST, i.sort_title COLLATE NOCASE",
	// When the person made it a favourite (the heart), newest first; the rest last.
	"-favorited": "(SELECT favorite_at FROM user_item_state WHERE user_id = %UID% AND item_id = i.id) DESC NULLS LAST, i.sort_title COLLATE NOCASE",
	"favorited":  "(SELECT favorite_at FROM user_item_state WHERE user_id = %UID% AND item_id = i.id) NULLS LAST, i.sort_title COLLATE NOCASE",
}

var baseCols = `i.id, i.library_id, i.type, i.title, COALESCE(i.original_title, ''), COALESCE(i.year, 0),
	COALESCE(i.idx, 0), COALESCE(i.absolute_idx, 0), COALESCE(i.disc, 0),
	COALESCE(i.parent_id, 0), COALESCE(i.grandparent_id, 0), COALESCE(p.title, ''), COALESCE(g.title, ''),
	COALESCE(i.artist_credit, ''), i.child_count, i.leaf_count, COALESCE(i.duration_ms, 0),
	COALESCE(i.originally_available_at, ''), i.available, i.match_state, i.added_at,
	COALESCE(` + art("poster", "i", "p", "g") + `, 0), COALESCE(` + art("backdrop", "i", "p", "g") + `, 0),
	COALESCE(` + art("thumb", "i") + `, 0), COALESCE(` + art("logo", "i", "p", "g") + `, 0)`

// cols adds the user's watch state to the summary columns (uid 0 = no user).
func cols(uid int64) string {
	u := strconv.FormatInt(uid, 10)
	return baseCols + `,
	COALESCE((SELECT view_offset_ms FROM user_item_state WHERE user_id = ` + u + ` AND item_id = i.id), 0),
	COALESCE((SELECT play_count FROM user_item_state WHERE user_id = ` + u + ` AND item_id = i.id), 0),
	COALESCE((SELECT last_viewed_at FROM user_item_state WHERE user_id = ` + u + ` AND item_id = i.id), ''),
	CASE WHEN i.type IN ('show', 'season', 'artist', 'album') THEN (SELECT COUNT(*) FROM items l
		JOIN user_item_state x ON x.item_id = l.id AND x.user_id = ` + u + ` AND x.play_count > 0
		WHERE (l.parent_id = i.id OR l.grandparent_id = i.id) AND l.type IN ('episode', 'track')) ELSE 0 END,
	COALESCE((SELECT rating FROM user_item_state WHERE user_id = ` + u + ` AND item_id = i.id), 0),
	COALESCE((SELECT watchlisted_at IS NOT NULL FROM user_item_state WHERE user_id = ` + u + ` AND item_id = i.id), 0),
	COALESCE(i.extra_type, ''), COALESCE(i.release_type, ''),
	` + audioFormatCol + `,
	COALESCE((SELECT AVG(rating) FROM user_item_state WHERE item_id = i.id AND rating > 0), 0),
	(SELECT COUNT(*) FROM user_item_state WHERE item_id = i.id AND rating > 0),
	COALESCE((SELECT favorite_at IS NOT NULL FROM user_item_state WHERE user_id = ` + u + ` AND item_id = i.id), 0),
	COALESCE((SELECT disliked_at IS NOT NULL FROM user_item_state WHERE user_id = ` + u + ` AND item_id = i.id), 0),
	COALESCE((SELECT liked_at IS NOT NULL FROM user_item_state WHERE user_id = ` + u + ` AND item_id = i.id), 0)`
}

// audioFormatCol is a track's audio format (codec|kbps|Hz|bits|channels) from its first
// available file; empty for everything else.
const audioFormatCol = `CASE WHEN i.type = 'track' THEN COALESCE((SELECT s.codec || '|' || COALESCE(s.bitrate_kbps, f.bitrate_kbps, 0) || '|' ||
		COALESCE(s.sample_rate, 0) || '|' || COALESCE(s.bit_depth, 0) || '|' || COALESCE(s.channels, 0)
		FROM media_versions v JOIN media_files f ON f.version_id = v.id JOIN streams s ON s.file_id = f.id AND s.kind = 'audio'
		WHERE v.item_id = i.id ORDER BY f.available DESC, s.id LIMIT 1), '') ELSE '' END`

// art builds a COALESCE over the selected artwork of kind for each aliased item, so
// episodes fall back to the season's/show's art and tracks to the album's.
func art(kind string, aliases ...string) string {
	parts := make([]string, len(aliases))
	for i, a := range aliases {
		parts[i] = "(SELECT id FROM artwork WHERE item_id = " + a + ".id AND kind = '" + kind + "' AND selected = 1 LIMIT 1)"
	}
	if len(parts) == 1 {
		return parts[0]
	}
	return "COALESCE(" + strings.Join(parts, ", ") + ")"
}

const summaryFrom = ` FROM items i LEFT JOIN items p ON p.id = i.parent_id LEFT JOIN items g ON g.id = i.grandparent_id`

func scanSummary(row interface{ Scan(...any) error }, extra ...any) (Summary, error) {
	var s Summary
	var added, audio string
	err := row.Scan(append([]any{&s.ID, &s.LibraryID, &s.Type, &s.Title, &s.OriginalTitle, &s.Year, &s.Index, &s.AbsIndex, &s.Disc,
		&s.ParentID, &s.GrandparentID, &s.ParentTitle, &s.GrandparentTitle, &s.ArtistCredit, &s.ChildCount, &s.LeafCount,
		&s.DurationMS, &s.ReleaseDate, &s.Available, &s.MatchState, &added, &s.Poster, &s.Backdrop, &s.Thumb, &s.Logo,
		&s.ViewOffsetMS, &s.ViewCount, &s.LastViewedAt, &s.WatchedLeaves, &s.UserRating, &s.Watchlisted, &s.ExtraType, &s.ReleaseType, &audio, &s.CommunityRating, &s.CommunityCount, &s.Favorite, &s.Disliked, &s.Liked}, extra...)...)
	s.AddedAt, _ = time.Parse(time.RFC3339Nano, added)
	s.Audio = parseAudioFormat(audio)
	return s, err
}

// List returns items of one type in a library.
func (s *Store) List(ctx context.Context, acc Access, libID int64, typ, sort string, f Filter, offset, limit int) ([]Summary, int, error) {
	order, ok := sorts[sort]
	if !ok {
		order = sorts["title"]
	}
	order = strings.ReplaceAll(order, "%UID%", strconv.FormatInt(acc.UserID, 10))
	if sort == "random" && f.Seed != 0 {
		// A seeded shuffle: the same order on every page, so paging neither repeats nor
		// skips titles (random() reshuffles each query).
		seed := f.Seed % 2147483647
		order = "((i.id * 1103515245 + " + strconv.FormatInt(seed, 10) + ") % 2147483647), i.id"
	}
	var total int
	ac, aargs := acc.clause()
	fc, fargs := f.clause(acc.UserID)
	args := append(append([]any{libID, typ}, aargs...), fargs...)
	where := ` WHERE i.library_id = ? AND i.type = ? AND i.extra_type IS NULL AND ` + ac + ` AND ` + fc
	if typ == "collection" {
		// TMDB collections of which the library has a single film aren't worth showing.
		where += ` AND (i.child_count >= 2 OR NOT EXISTS (SELECT 1 FROM external_ids x WHERE x.item_id = i.id AND x.provider = 'tmdb_collection'))`
	}
	if err := s.db.QueryRowContext(ctx, `SELECT COUNT(*)`+summaryFrom+where, args...).Scan(&total); err != nil {
		return nil, 0, err
	}
	rows, err := s.db.QueryContext(ctx, `SELECT `+cols(acc.UserID)+summaryFrom+where+` ORDER BY `+order+` LIMIT ? OFFSET ?`,
		append(args, limit, offset)...)
	if err != nil {
		return nil, 0, err
	}
	out, err := collect(rows)
	return out, total, err
}

// Children returns an item's direct children in natural order (season/episode/disc/track number).
func (s *Store) Children(ctx context.Context, acc Access, parentID int64, offset, limit int) ([]Summary, int, error) {
	return s.ChildrenFavorites(ctx, acc, parentID, false, offset, limit)
}

// ChildrenFavorites is Children, limited when favOnly is set to the person's favourites and
// the children holding one (a show's seasons with a favourite episode, an artist's albums
// with a favourite song).
func (s *Store) ChildrenFavorites(ctx context.Context, acc Access, parentID int64, favOnly bool, offset, limit int) ([]Summary, int, error) {
	if favOnly {
		acc.extra = append(append([]string{}, acc.extra...), `(`+favoriteCond(acc.UserID, "i")+` OR EXISTS (SELECT 1 FROM items fl
			JOIN user_item_state fx ON fx.item_id = fl.id AND fx.user_id = `+strconv.FormatInt(acc.UserID, 10)+` AND fx.favorite_at IS NOT NULL
			WHERE fl.parent_id = i.id OR fl.grandparent_id = i.id))`)
	}
	// A smart collection's members are whatever its saved filter matches now (META-7).
	if sc, ok := s.Smart(ctx, parentID); ok {
		if sc.Max > 0 {
			if offset >= sc.Max {
				return []Summary{}, sc.Max, nil
			}
			if offset+limit > sc.Max {
				limit = sc.Max - offset
			}
		}
		list, total, err := s.List(ctx, acc, sc.LibraryID, sc.ItemType, sc.Sort, sc.Filter, offset, limit)
		if sc.Max > 0 && total > sc.Max {
			total = sc.Max
		}
		if err == nil && acc.LibraryIDs == nil && acc.MaxRating == "" && len(acc.extra) == 0 {
			// Keep the count shown on the collection's card current.
			s.db.ExecContext(ctx, `UPDATE items SET child_count = ?, leaf_count = ? WHERE id = ? AND child_count IS NOT ?`, total, total, parentID, total)
		}
		return list, total, err
	}
	var total int
	ac, aargs := acc.clause()
	args := append([]any{parentID}, aargs...)
	// A collection's children are its members, oldest first; everything else uses parent_id.
	where := `i.parent_id = ?`
	order := `CASE WHEN i.type = 'album' THEN COALESCE(i.year, 9999) END DESC, COALESCE(i.disc, 0), COALESCE(i.idx, 0), i.sort_title COLLATE NOCASE`
	var typ string
	s.db.QueryRowContext(ctx, `SELECT type FROM items WHERE id = ?`, parentID).Scan(&typ)
	if typ == "collection" {
		where = `i.id IN (SELECT item_id FROM collection_items WHERE collection_id = ?)`
		order = `COALESCE(i.year, 9999), i.sort_title COLLATE NOCASE`
	}
	if err := s.db.QueryRowContext(ctx, `SELECT COUNT(*)`+summaryFrom+` WHERE `+where+` AND i.extra_type IS NULL AND `+ac, args...).Scan(&total); err != nil {
		return nil, 0, err
	}
	rows, err := s.db.QueryContext(ctx, `SELECT `+cols(acc.UserID)+summaryFrom+`
		WHERE `+where+` AND i.extra_type IS NULL AND `+ac+`
		ORDER BY `+order+`
		LIMIT ? OFFSET ?`, append(args, limit, offset)...)
	if err != nil {
		return nil, 0, err
	}
	out, err := collect(rows)
	return out, total, err
}

func collect(rows *sql.Rows) ([]Summary, error) {
	defer rows.Close()
	out := []Summary{}
	for rows.Next() {
		s, err := scanSummary(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, s)
	}
	return out, rows.Err()
}

// Visible returns ErrNotFound unless the item exists and acc may see it.
func (s *Store) Visible(ctx context.Context, acc Access, id int64) error {
	ac, aargs := acc.clause()
	var one int
	err := s.db.QueryRowContext(ctx, `SELECT 1`+summaryFrom+` WHERE i.id = ? AND `+ac, append([]any{id}, aargs...)...).Scan(&one)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrNotFound
	}
	return err
}

var searchTypes = []string{"movie", "show", "episode", "artist", "album", "track", "video"}

// SearchGroup is one item type's results.
type SearchGroup struct {
	Type  string
	Items []Summary
}

// Search does a prefix full-text search over titles in the given libraries.
func (s *Store) Search(ctx context.Context, acc Access, query string, perType int) ([]SearchGroup, error) {
	return s.SearchFavorites(ctx, acc, query, perType, false)
}

// SearchFavorites is Search, limited to the person's favourites when favOnly is set.
// Titles with every word come first, then titles with any of them, so "willy wonka"
// still finds "Wonka".
func (s *Store) SearchFavorites(ctx context.Context, acc Access, query string, perType int, favOnly bool) ([]SearchGroup, error) {
	words := searchWords(query)
	if len(words) == 0 {
		return []SearchGroup{}, nil
	}
	ac, aargs := acc.clause()
	if favOnly {
		ac += ` AND ` + favoriteCond(acc.UserID, "i")
	}
	find := func(match string) ([]Summary, error) {
		rows, err := s.db.QueryContext(ctx, `SELECT `+cols(acc.UserID)+` FROM items_fts f JOIN items i ON i.id = f.rowid
		LEFT JOIN items p ON p.id = i.parent_id LEFT JOIN items g ON g.id = i.grandparent_id
		WHERE items_fts MATCH ? AND i.extra_type IS NULL AND i.type IN ('movie','show','episode','artist','album','track','video') AND `+ac+`
		ORDER BY bm25(items_fts, 10.0, 5.0, 1.0, 4.0) LIMIT 400`, append([]any{match}, aargs...)...)
		if err != nil {
			return nil, err
		}
		return collect(rows)
	}
	all, err := find(ftsQuery(words, " "))
	if err != nil {
		return nil, err
	}
	if any := significantWords(words); len(words) > 1 && len(any) > 0 {
		more, err := find(ftsQuery(any, " OR "))
		if err != nil {
			return nil, err
		}
		seen := map[int64]bool{}
		for _, it := range all {
			seen[it.ID] = true
		}
		for _, it := range more {
			if !seen[it.ID] {
				all = append(all, it)
			}
		}
	}
	byType := map[string][]Summary{}
	for _, it := range all {
		if len(byType[it.Type]) < perType {
			byType[it.Type] = append(byType[it.Type], it)
		}
	}
	out := []SearchGroup{}
	for _, t := range searchTypes {
		if len(byType[t]) > 0 {
			out = append(out, SearchGroup{Type: t, Items: byType[t]})
		}
	}
	return out, nil
}

func searchWords(q string) []string {
	return strings.FieldsFunc(q, func(r rune) bool { return !unicode.IsLetter(r) && !unicode.IsDigit(r) })
}

// searchStopWords are too common to find a title on their own.
var searchStopWords = map[string]bool{"the": true, "a": true, "an": true, "and": true, "of": true, "in": true, "on": true,
	"to": true, "for": true, "at": true, "by": true, "with": true, "from": true, "le": true, "la": true, "les": true, "el": true, "de": true}

// significantWords drops stop words and single letters, which would match half the library.
func significantWords(words []string) []string {
	var out []string
	for _, w := range words {
		if len([]rune(w)) > 1 && !searchStopWords[strings.ToLower(w)] {
			out = append(out, w)
		}
	}
	return out
}

// ftsQuery turns words into an FTS5 prefix query, each word matching the start of a word
// in the title: joined by " " every word must match ("matr reload" → "matr"* "reload"*),
// joined by " OR " any of them.
func ftsQuery(words []string, join string) string {
	terms := make([]string, len(words))
	for i, w := range words {
		terms[i] = `"` + w + `"*`
	}
	return strings.Join(terms, join)
}

// Get returns full item detail. File paths are included only when withPaths is set (admins).
func (s *Store) Get(ctx context.Context, acc Access, id int64, withPaths bool) (Detail, error) {
	var d Detail
	ac, aargs := acc.clause()
	sum, err := scanSummary(s.db.QueryRowContext(ctx, `SELECT `+cols(acc.UserID)+summaryFrom+` WHERE i.id = ? AND `+ac, append([]any{id}, aargs...)...))
	if errors.Is(err, sql.ErrNoRows) {
		return d, ErrNotFound
	}
	if err != nil {
		return d, err
	}
	d.Summary = sum
	var lockedJSON string
	if err := s.db.QueryRowContext(ctx, `SELECT COALESCE(summary, ''), COALESCE(tagline, ''), COALESCE(content_rating, ''), COALESCE(studio, ''),
		COALESCE(audience_rating, 0), COALESCE(imdb_rating, 0), COALESCE(imdb_votes, 0), COALESCE(rt_critic, -1), COALESCE(metacritic, -1),
		COALESCE(anilist_score, 0), locked_fields FROM items WHERE id = ?`, id).Scan(&d.Plot, &d.Tagline, &d.ContentRating, &d.Studio, &d.AudienceRating,
		&d.IMDbRating, &d.IMDbVotes, &d.RTCritic, &d.Metacritic, &d.AniListScore, &lockedJSON); err != nil {
		return d, err
	}
	var lockedCols []string
	json.Unmarshal([]byte(lockedJSON), &lockedCols)
	d.LockedFields = LockedAPIFields(lockedCols)
	d.Credits = []Credit{}
	if err := eachRow(ctx, s.db, `SELECT p.id, p.name, c.role, COALESCE(c.character, ''), p.photo_path IS NOT NULL
		FROM credits c JOIN people p ON p.id = c.person_id WHERE c.item_id = ?
		ORDER BY CASE c.role WHEN 'actor' THEN 1 ELSE 0 END, c.ord`, []any{id}, func(r *sql.Rows) error {
		var c Credit
		err := r.Scan(&c.PersonID, &c.Name, &c.Role, &c.Character, &c.HasPhoto)
		d.Credits = append(d.Credits, c)
		return err
	}); err != nil {
		return d, err
	}

	d.Styles, d.Moods, d.Countries = []string{}, []string{}, []string{}
	if err := eachRow(ctx, s.db, `SELECT t.kind, t.name FROM item_tags it JOIN tags t ON t.id = it.tag_id
		WHERE it.item_id = ? AND t.kind IN ('style', 'mood', 'country') ORDER BY t.name`, []any{id}, func(r *sql.Rows) error {
		var kind, name string
		if err := r.Scan(&kind, &name); err != nil {
			return err
		}
		switch kind {
		case "style":
			d.Styles = append(d.Styles, name)
		case "mood":
			d.Moods = append(d.Moods, name)
		case "country":
			d.Countries = append(d.Countries, name)
		}
		return nil
	}); err != nil {
		return d, err
	}
	d.Genres = []string{}
	if err := eachRow(ctx, s.db, `SELECT t.name FROM item_tags it JOIN tags t ON t.id = it.tag_id WHERE it.item_id = ? AND t.kind = 'genre' ORDER BY t.name`,
		[]any{id}, func(r *sql.Rows) error {
			var g string
			err := r.Scan(&g)
			d.Genres = append(d.Genres, g)
			return err
		}); err != nil {
		return d, err
	}
	d.ExternalIDs = map[string]string{}
	if err := eachRow(ctx, s.db, `SELECT provider, value FROM external_ids WHERE item_id = ?`, []any{id}, func(r *sql.Rows) error {
		var p, v string
		err := r.Scan(&p, &v)
		d.ExternalIDs[p] = v
		return err
	}); err != nil {
		return d, err
	}

	d.Versions = []Version{}
	fileIdx := map[int64]*File{}
	if err := eachRow(ctx, s.db, `SELECT v.id, v.label, f.id, f.path, f.size, COALESCE(f.duration_ms, 0), COALESCE(f.container, ''),
			COALESCE(f.video_codec, ''), COALESCE(f.audio_codec, ''), COALESCE(f.hdr_format, ''), COALESCE(f.bitrate_kbps, 0),
			COALESCE(f.width, 0), COALESCE(f.height, 0), COALESCE(f.dv_profile, 0), f.part_index, f.available,
			COALESCE(f.check_error, ''), COALESCE(f.timing_error, '')
		FROM media_versions v JOIN media_files f ON f.version_id = v.id WHERE v.item_id = ? ORDER BY v.id, f.part_index`,
		[]any{id}, func(r *sql.Rows) error {
			var vid int64
			var label, damaged, mistimed string
			var f File
			if err := r.Scan(&vid, &label, &f.ID, &f.Path, &f.Size, &f.DurationMS, &f.Container, &f.VideoCodec, &f.AudioCodec,
				&f.HDRFormat, &f.BitrateKbps, &f.Width, &f.Height, &f.DVProfile, &f.PartIndex, &f.Available, &damaged, &mistimed); err != nil {
				return err
			}
			if !withPaths {
				f.Path = ""
			} else {
				if damaged != "" {
					f.Problems = append(f.Problems, Problem{Check: "unplayable", Detail: damaged})
				}
				if mistimed != "" {
					f.Problems = append(f.Problems, Problem{Check: "frameTiming", Detail: mistimed})
				}
			}
			if n := len(d.Versions); n == 0 || d.Versions[n-1].ID != vid {
				d.Versions = append(d.Versions, Version{ID: vid, Label: label})
			}
			v := &d.Versions[len(d.Versions)-1]
			f.Streams = []Stream{}
			v.Files = append(v.Files, f)
			return nil
		}); err != nil {
		return d, err
	}
	for vi := range d.Versions {
		for fi := range d.Versions[vi].Files {
			f := &d.Versions[vi].Files[fi]
			fileIdx[f.ID] = f
		}
	}
	if err := s.loadStreams(ctx, fileIdx); err != nil {
		return d, err
	}

	d.Chapters = []Chapter{}
	if len(d.Versions) > 0 && len(d.Versions[0].Files) > 0 {
		if err := eachRow(ctx, s.db, `SELECT COALESCE(title, ''), start_ms, end_ms FROM markers WHERE file_id = ? AND kind = 'chapter' ORDER BY start_ms`,
			[]any{d.Versions[0].Files[0].ID}, func(r *sql.Rows) error {
				var c Chapter
				err := r.Scan(&c.Title, &c.StartMS, &c.EndMS)
				d.Chapters = append(d.Chapters, c)
				return err
			}); err != nil {
			return d, err
		}
	}
	return d, nil
}

// loadStreams fills in the streams of the files in idx.
func (s *Store) loadStreams(ctx context.Context, idx map[int64]*File) error {
	if len(idx) == 0 {
		return nil
	}
	ids := make([]any, 0, len(idx))
	for id := range idx {
		ids = append(ids, id)
	}
	in := "?" + strings.Repeat(",?", len(ids)-1)
	return eachRow(ctx, s.db, `SELECT id, file_id, kind, codec, COALESCE(profile, ''), COALESCE(language, ''), COALESCE(title, ''),
			is_default, is_forced, is_hearing_impaired, external_path IS NOT NULL, COALESCE(channels, 0), COALESCE(channel_layout, ''),
			COALESCE(sample_rate, 0), COALESCE(bitrate_kbps, 0), COALESCE(width, 0), COALESCE(height, 0), COALESCE(frame_rate, 0),
			COALESCE(bit_depth, 0), language_detected
		FROM streams WHERE file_id IN (`+in+`)
		ORDER BY CASE kind WHEN 'video' THEN 0 WHEN 'audio' THEN 1 ELSE 2 END, external_path IS NOT NULL, stream_index, id`,
		ids, func(r *sql.Rows) error {
			var st Stream
			var fileID int64
			if err := r.Scan(&st.ID, &fileID, &st.Kind, &st.Codec, &st.Profile, &st.Language, &st.Title, &st.Default, &st.Forced,
				&st.HearingImpaired, &st.External, &st.Channels, &st.ChannelLayout, &st.SampleRate, &st.BitrateKbps,
				&st.Width, &st.Height, &st.FrameRate, &st.Depth, &st.LanguageDetected); err != nil {
				return err
			}
			f := idx[fileID]
			f.Streams = append(f.Streams, st)
			return nil
		})
}

// Files loads media files by id, with paths and streams (for administrators: Library
// Health compares them). Unknown ids are left out.
func (s *Store) Files(ctx context.Context, ids []int64) (map[int64]*File, error) {
	out := map[int64]*File{}
	if len(ids) == 0 {
		return out, nil
	}
	args := make([]any, len(ids))
	for i, id := range ids {
		args[i] = id
	}
	in := "?" + strings.Repeat(",?", len(ids)-1)
	if err := eachRow(ctx, s.db, `SELECT f.id, f.path, f.size, COALESCE(f.duration_ms, 0), COALESCE(f.container, ''),
			COALESCE(f.video_codec, ''), COALESCE(f.audio_codec, ''), COALESCE(f.hdr_format, ''), COALESCE(f.bitrate_kbps, 0),
			COALESCE(f.width, 0), COALESCE(f.height, 0), COALESCE(f.dv_profile, 0), f.part_index, f.available
		FROM media_files f WHERE f.id IN (`+in+`)`, args, func(r *sql.Rows) error {
		f := &File{Streams: []Stream{}}
		if err := r.Scan(&f.ID, &f.Path, &f.Size, &f.DurationMS, &f.Container, &f.VideoCodec, &f.AudioCodec,
			&f.HDRFormat, &f.BitrateKbps, &f.Width, &f.Height, &f.DVProfile, &f.PartIndex, &f.Available); err != nil {
			return err
		}
		out[f.ID] = f
		return nil
	}); err != nil {
		return nil, err
	}
	return out, s.loadStreams(ctx, out)
}

func eachRow(ctx context.Context, db *sql.DB, q string, args []any, fn func(*sql.Rows) error) error {
	rows, err := db.QueryContext(ctx, q, args...)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		if err := fn(rows); err != nil {
			return err
		}
	}
	return rows.Err()
}
