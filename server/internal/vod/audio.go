package vod

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"time"
)

// Audio languages of films on demand (LIVE-6, PLAY-8), kept from probes of their files: a library
// film with no audio in someone's language plays a copy on demand that has it instead.

// AudioMaxAge is how long a film's audio languages are trusted before it's probed again.
const AudioMaxAge = 30 * 24 * time.Hour

// MovieAudio returns a film's audio languages, in track order ("" for a track that doesn't
// say). ok is false when they aren't known, or were read longer ago than AudioMaxAge.
func (s *Service) MovieAudio(ctx context.Context, movieID int64) (langs []string, ok bool, err error) {
	var list, at string
	err = s.DB.QueryRowContext(ctx, `SELECT languages, checked_at FROM vod_audio WHERE movie_id=?`, movieID).Scan(&list, &at)
	if errors.Is(err, sql.ErrNoRows) {
		return nil, false, nil
	}
	if err != nil {
		return nil, false, err
	}
	if t, perr := time.Parse(time.RFC3339, at); perr != nil || time.Since(t) > AudioMaxAge {
		return nil, false, nil
	}
	if list != "" {
		langs = strings.Split(list, ",")
	}
	return langs, true, nil
}

// StoreMovieAudio keeps a film's audio languages.
func (s *Service) StoreMovieAudio(ctx context.Context, movieID int64, langs []string) error {
	_, err := s.DB.ExecContext(ctx, `INSERT INTO vod_audio (movie_id, languages, checked_at) VALUES (?, ?, ?)
		ON CONFLICT (movie_id) DO UPDATE SET languages = excluded.languages, checked_at = excluded.checked_at`,
		movieID, strings.Join(langs, ","), time.Now().UTC().Format(time.RFC3339))
	return err
}

// MoviesForTMDB lists the films on demand matched to a TMDB id, from every source, oldest
// first.
func (s *Service) MoviesForTMDB(ctx context.Context, tmdbID int) ([]int64, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT id FROM vod_movies WHERE tmdb_id = ? AND match_state = 'matched' ORDER BY id`, tmdbID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []int64
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		out = append(out, id)
	}
	return out, rows.Err()
}
