// Package stats summarises play history (ADM-4): what was played, by whom, on what, and
// how it was delivered, Tautulli-style. Per-user reports double as "Year in music"
// (MUSIC-11).
package stats

import (
	"context"
	"database/sql"
	"fmt"
	"sort"
	"time"

	"marquee/internal/i18n"
	"marquee/internal/plays"
)

type Count struct {
	ID    int64
	Title string
	Sub   string // e.g. an album's artist
	Plays int
	Hours float64
}

type Day struct {
	Date         string // YYYY-MM-DD, server local time
	Video, Music int
	Hours        float64
}

type Report struct {
	Since                time.Time
	Plays                int
	Hours                float64
	Users                int
	Days                 []Day
	Movies, Shows        []Count
	Artists, Albums      []Count
	Tracks               []Count
	People               []Count // users
	Platforms            []Count
	Methods              map[string]int // direct_play, direct_stream, transcode
	Local, Remote        int
	MusicHours, VideoHrs float64
	Playlists            []Playlist
	HomeRows             []HomeRow
}

// HomeRow is how one kind of Home row did for movies and shows (USER-16).
type HomeRow struct {
	Row, Label            string
	Shown, Plays, Viewers int
	Finished              float64 // share of plays watched to the end (90%)
}

// homeRowLabels names Home rows (and families of rows) by their ids.
var homeRowLabels = map[string]string{
	"continue-watching": i18n.K("Continue Watching"), "watchlist": i18n.K("Your Watchlist"), "recommended": i18n.K("Recommended for You"),
	"because-you-watched": i18n.K("Because You Watched"), "continue-saga": i18n.K("Continue the Saga"), "more-from": i18n.K("More From People You Love"),
	"holiday": i18n.K("Holiday Picks"), "new-releases": i18n.K("New Releases"), "top-rated": i18n.K("Top Rated"), "hidden-gems": i18n.K("Hidden Gems"),
	"trending": i18n.K("Trending Now"), "genres": i18n.K("Your Genres"), "acclaimed": i18n.K("Critically Acclaimed"), "binge-worthy": i18n.K("Binge-Worthy Shows"),
	"short-films": i18n.K("Under 95 Minutes"), "decades": i18n.K("Best of a Decade"), "classics": i18n.K("Timeless Classics"),
	"family": i18n.K("Family Movie Night"), "international": i18n.K("International Picks"), "watch-again": i18n.K("Watch It Again"),
	"favorites": i18n.K("Your Favourites"), "recent": i18n.K("Recently Added"), "played": i18n.K("Recently Played"),
}

// Playlist is how the music played from one kind of station or mix went (MUSIC-17).
type Playlist struct {
	Context, Label    string
	Plays, Listeners  int
	Finished, Skipped float64 // shares of the plays
	Favourited        int     // tracks favourited within a week of a play from here
}

// playlistLabels names the contexts the apps send (Station.context).
var playlistLabels = map[string]string{
	"mix:daily": i18n.K("Daily Mixes"), "mix:discovery": i18n.K("Discovery Mix"), "mix:rediscover": i18n.K("Rediscover"), "mix:new": i18n.K("New Music Mix"),
	"mix:decade": i18n.K("Decade Mix"), "mix:time": i18n.K("Time of day Mix"), "mix:favorites": i18n.K("Favourites Mix"),
	"radio:item": i18n.K("Artist, album and song radios"), "radio:genre": i18n.K("Genre radios"), "radio:decade": i18n.K("Decade radios"),
	"radio:mood": i18n.K("Mood radios"), "radio:favourites": i18n.K("Favourites Radio"), "radio:library": i18n.K("Library Radio"),
	"muse": i18n.K("Muse playlists"), "journey": i18n.K("Sound Journeys"), "dj": i18n.K("DJ picks"),
}

// PlaylistLabel names a context in English, to show with i18n.T ("" for one the apps don't send).
func PlaylistLabel(c string) string { return playlistLabels[c] }

// hours is how long a play lasted: wall time from start to stop, but never longer than
// the item (a paused-overnight session shouldn't count as eight hours of watching).
const hours = `MIN(MAX(julianday(COALESCE(h.stopped_at, h.started_at)) - julianday(h.started_at), 0) * 24,
	CASE WHEN i.duration_ms > 0 THEN i.duration_ms / 3600000.0 ELSE 24 END)`

// play is what a history row counts as: the sessions of a film or episode carried on until it's
// finished are one play.
const play = plays.Key

const from = ` FROM play_history h LEFT JOIN items i ON i.id = h.item_id `

// notRecording leaves out items in the Live TV recordings libraries.
const notRecording = `i.library_id NOT IN (SELECT id FROM libraries WHERE recordings = 1)`

// Build makes a report for the last days days (0 = all time), for one user or everyone.
func Build(ctx context.Context, db *sql.DB, days int, userID int64, limit int) (Report, error) {
	r := Report{Methods: map[string]int{}}
	where := ` WHERE 1 = 1`
	var args []any
	if days > 0 {
		r.Since = time.Now().AddDate(0, 0, -days)
		where += ` AND h.started_at >= ?`
		args = append(args, r.Since.UTC().Format("2006-01-02T15:04:05.000Z"))
	}
	if userID > 0 {
		where += ` AND h.user_id = ?`
		args = append(args, userID)
	}
	if err := db.QueryRowContext(ctx, `SELECT COUNT(DISTINCT `+play+`), COALESCE(SUM(`+hours+`), 0), COUNT(DISTINCT h.user_id),
		COALESCE(SUM(CASE WHEN i.type = 'track' THEN `+hours+` END), 0)`+from+where, args...).
		Scan(&r.Plays, &r.Hours, &r.Users, &r.MusicHours); err != nil {
		return r, err
	}
	r.VideoHrs = r.Hours - r.MusicHours

	// A play counts on the day it started (or was first carried on in the period); the hours on
	// the days they were watched.
	rows, err := db.QueryContext(ctx, `SELECT d, SUM(starts AND NOT music), SUM(starts AND music), SUM(hrs) FROM (
		SELECT date(h.started_at, 'localtime') AS d, COALESCE(i.type = 'track', 0) AS music, `+hours+` AS hrs,
			ROW_NUMBER() OVER (PARTITION BY `+play+` ORDER BY h.started_at, h.id) = 1 AS starts`+
		from+where+`) GROUP BY d ORDER BY d`, args...)
	if err != nil {
		return r, err
	}
	for rows.Next() {
		var d Day
		if err := rows.Scan(&d.Date, &d.Video, &d.Music, &d.Hours); err != nil {
			rows.Close()
			return r, err
		}
		r.Days = append(r.Days, d)
	}
	rows.Close()

	top := func(dst *[]Count, idCol, titleCol, subCol, join, cond string) error {
		q := fmt.Sprintf(`SELECT %s, %s, %s, COUNT(DISTINCT `+play+`), SUM(%s)`+from+join+where+` AND %s AND %s IS NOT NULL
			GROUP BY %s ORDER BY COUNT(DISTINCT `+play+`) DESC, SUM(%s) DESC LIMIT ?`, idCol, titleCol, subCol, hours, cond, idCol, idCol, hours)
		rows, err := db.QueryContext(ctx, q, append(append([]any{}, args...), limit)...)
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var c Count
			var id any
			var sub sql.NullString
			if err := rows.Scan(&id, &c.Title, &sub, &c.Plays, &c.Hours); err != nil {
				return err
			}
			c.ID, _ = id.(int64) // platforms are grouped by name, not id
			c.Sub = sub.String
			*dst = append(*dst, c)
		}
		return rows.Err()
	}
	steps := []func() error{
		// Live TV recordings aren't listed (they're only under Live TV → Recordings); their
		// plays still count in the totals.
		func() error {
			return top(&r.Movies, "i.id", "i.title", "i.year", "", "i.type = 'movie' AND "+notRecording)
		},
		func() error {
			return top(&r.Shows, "i.grandparent_id", "g.title", "g.year", "LEFT JOIN items g ON g.id = i.grandparent_id ", "i.type = 'episode' AND "+notRecording)
		},
		func() error {
			return top(&r.Artists, "i.grandparent_id", "g.title", "NULL", "LEFT JOIN items g ON g.id = i.grandparent_id ", "i.type = 'track'")
		},
		func() error {
			return top(&r.Albums, "i.parent_id", "p.title", "COALESCE(p.artist_credit, g.title)",
				"LEFT JOIN items p ON p.id = i.parent_id LEFT JOIN items g ON g.id = i.grandparent_id ", "i.type = 'track'")
		},
		func() error {
			return top(&r.Tracks, "i.id", "i.title", "COALESCE(i.artist_credit, g.title)", "LEFT JOIN items g ON g.id = i.grandparent_id ", "i.type = 'track'")
		},
		func() error {
			return top(&r.People, "h.user_id", "COALESCE(u.display_name, u.username)", "NULL", "LEFT JOIN users u ON u.id = h.user_id ", "1 = 1")
		},
		func() error {
			return top(&r.Platforms, "COALESCE(d.platform, h.source)", "COALESCE(d.platform, h.source)", "NULL",
				"LEFT JOIN devices d ON d.id = h.device_id ", "1 = 1")
		},
	}
	for _, step := range steps {
		if err := step(); err != nil {
			return r, err
		}
	}

	rows, err = db.QueryContext(ctx, `SELECT COALESCE(h.decision, ''), COALESCE(h.network_class, ''), COUNT(DISTINCT `+play+`)`+from+where+
		` GROUP BY 1, 2`, args...)
	if err != nil {
		return r, err
	}
	defer rows.Close()
	for rows.Next() {
		var method, network string
		var n int
		if err := rows.Scan(&method, &network, &n); err != nil {
			return r, err
		}
		if method != "" {
			r.Methods[method] += n
		}
		switch network {
		case "local":
			r.Local += n
		case "remote":
			r.Remote += n
		}
	}
	if err := rows.Err(); err != nil {
		return r, err
	}
	if r.Playlists, err = playlists(ctx, db, where, args); err != nil {
		return r, err
	}
	r.HomeRows, err = homeRows(ctx, db, where, args, r.Since, userID)
	return r, err
}

// homeRows sums the movie and episode plays by the Home row they came from (context
// home:{row}), with how many titles each row showed in the period.
func homeRows(ctx context.Context, db *sql.DB, where string, args []any, since time.Time, userID int64) ([]HomeRow, error) {
	byRow := map[string]*HomeRow{}
	get := func(row string) *HomeRow {
		if byRow[row] == nil {
			label := i18n.T(ctx, homeRowLabels[row])
			if label == "" {
				label = row
			}
			byRow[row] = &HomeRow{Row: row, Label: label}
		}
		return byRow[row]
	}
	rows, err := db.QueryContext(ctx, `SELECT SUBSTR(h.context, 6), COUNT(DISTINCT `+play+`), COUNT(DISTINCT h.user_id),
		COUNT(DISTINCT CASE WHEN i.duration_ms > 0 AND EXISTS (SELECT 1 FROM play_history f WHERE (f.id = `+play+` OR f.play_id = `+play+`)
			AND f.position_ms >= i.duration_ms * 0.9) THEN `+play+` END)`+
		from+where+` AND i.type IN ('movie', 'episode') AND h.context LIKE 'home:%' GROUP BY h.context`, args...)
	if err != nil {
		return nil, err
	}
	for rows.Next() {
		var row string
		var plays, viewers, finished int
		if err := rows.Scan(&row, &plays, &viewers, &finished); err != nil {
			rows.Close()
			return nil, err
		}
		r := get(row)
		r.Plays, r.Viewers = plays, viewers
		if plays > 0 {
			r.Finished = float64(finished) / float64(plays)
		}
	}
	rows.Close()
	q, qargs := `SELECT row_id, COUNT(*) FROM home_shown WHERE 1 = 1`, []any{}
	if !since.IsZero() {
		q += ` AND shown_at >= ?`
		qargs = append(qargs, since.UTC().Format("2006-01-02T15:04:05.000Z"))
	}
	if userID != 0 {
		q += ` AND user_id = ?`
		qargs = append(qargs, userID)
	}
	rows, err = db.QueryContext(ctx, q+` GROUP BY row_id`, qargs...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var row string
		var n int
		if err := rows.Scan(&row, &n); err != nil {
			return nil, err
		}
		get(row).Shown = n
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	out := make([]HomeRow, 0, len(byRow))
	for _, r := range byRow {
		out = append(out, *r)
	}
	sort.Slice(out, func(a, b int) bool {
		if out[a].Plays != out[b].Plays {
			return out[a].Plays > out[b].Plays
		}
		if out[a].Shown != out[b].Shown {
			return out[a].Shown > out[b].Shown
		}
		return out[a].Row < out[b].Row
	})
	return out, nil
}

// playlists sums the music plays by what they were started from: plays, listeners, how many
// were played to the end (80%) and skipped (stopped in the first 30 s, before half way), and
// the tracks favourited within a week of such a play.
func playlists(ctx context.Context, db *sql.DB, where string, args []any) ([]Playlist, error) {
	rows, err := db.QueryContext(ctx, `SELECT h.context, COUNT(*), COUNT(DISTINCT h.user_id),
		SUM(CASE WHEN i.duration_ms > 0 AND COALESCE(h.position_ms, 0) >= i.duration_ms * 0.8 THEN 1 ELSE 0 END),
		SUM(CASE WHEN h.stopped_at IS NOT NULL AND COALESCE(h.position_ms, 0) < MIN(30000, COALESCE(i.duration_ms, 60000) / 2) THEN 1 ELSE 0 END),
		(SELECT COUNT(DISTINCT s.user_id || ':' || s.item_id) FROM play_history h2 JOIN user_item_state s ON s.user_id = h2.user_id AND s.item_id = h2.item_id
			WHERE h2.context = h.context AND h2.id IN (SELECT h.id`+from+where+` AND h.context IS NOT NULL)
			  AND s.favorite_at >= h2.started_at AND julianday(s.favorite_at) - julianday(h2.started_at) <= 7)`+
		from+where+` AND i.type = 'track' AND h.context IS NOT NULL GROUP BY h.context ORDER BY COUNT(*) DESC`, append(append([]any{}, args...), args...)...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []Playlist
	for rows.Next() {
		var p Playlist
		var finished, skipped int
		if err := rows.Scan(&p.Context, &p.Plays, &p.Listeners, &finished, &skipped, &p.Favourited); err != nil {
			return nil, err
		}
		if p.Label = i18n.T(ctx, PlaylistLabel(p.Context)); p.Label == "" {
			p.Label = p.Context
		}
		if p.Plays > 0 {
			p.Finished, p.Skipped = float64(finished)/float64(p.Plays), float64(skipped)/float64(p.Plays)
		}
		out = append(out, p)
	}
	return out, rows.Err()
}
