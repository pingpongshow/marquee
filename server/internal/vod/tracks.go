package vod

import (
	"context"
	"database/sql"
	"errors"

	"marquee/internal/playback"
)

// The audio and subtitles someone chose for a film, or for a show's episodes, are kept and
// used the next time it plays (PLAY-8). Exactly one of movieID and episodeID is set.

// trackKey is the column and id a film's or episode's choice is kept under.
func (s *Service) trackKey(ctx context.Context, movieID, episodeID int64) (column string, id int64, err error) {
	if episodeID == 0 {
		return "movie_id", movieID, nil
	}
	err = s.DB.QueryRowContext(ctx, `SELECT series_id FROM vod_episodes WHERE id = ?`, episodeID).Scan(&id)
	return "series_id", id, err
}

// TrackChoice returns what the person last chose for the film, or for the episode's show.
func (s *Service) TrackChoice(ctx context.Context, userID, movieID, episodeID int64) (playback.TrackChoice, error) {
	var c playback.TrackChoice
	column, id, err := s.trackKey(ctx, movieID, episodeID)
	if err != nil {
		return c, err
	}
	var audio, audioTitle, sub, subTitle sql.NullString
	var forced sql.NullBool
	err = s.DB.QueryRowContext(ctx, `SELECT audio_language, audio_title, subtitle_language, subtitle_title, subtitle_forced
		FROM vod_track_choices WHERE user_id = ? AND `+column+` = ?`, userID, id).Scan(&audio, &audioTitle, &sub, &subTitle, &forced)
	if errors.Is(err, sql.ErrNoRows) {
		return c, nil
	}
	c = playback.TrackChoice{AudioLang: audio.String, AudioTitle: audioTitle.String, SubtitleLang: sub.String, SubtitleTitle: subTitle.String}
	if forced.Valid {
		c.SubtitleForced = &forced.Bool
	}
	return c, err
}

// StoreTrackChoice keeps a choice; the part of it that wasn't chosen now stays as it was.
func (s *Service) StoreTrackChoice(ctx context.Context, userID, movieID, episodeID int64, c playback.TrackChoice) error {
	if c.AudioLang == "" && c.SubtitleLang == "" {
		return nil
	}
	column, id, err := s.trackKey(ctx, movieID, episodeID)
	if err != nil {
		return err
	}
	_, err = s.DB.ExecContext(ctx, `INSERT INTO vod_track_choices
		(user_id, `+column+`, audio_language, audio_title, subtitle_language, subtitle_title, subtitle_forced)
		VALUES (?1, ?2, NULLIF(?3, ''), NULLIF(?4, ''), NULLIF(?5, ''), NULLIF(?6, ''), ?7)
		ON CONFLICT (user_id, `+column+`) WHERE `+column+` IS NOT NULL DO UPDATE SET
		audio_title = CASE WHEN ?3 != '' THEN NULLIF(?4, '') ELSE audio_title END,
		audio_language = COALESCE(excluded.audio_language, audio_language),
		subtitle_title = CASE WHEN ?5 != '' THEN NULLIF(?6, '') ELSE subtitle_title END,
		subtitle_forced = CASE WHEN ?5 != '' THEN ?7 ELSE subtitle_forced END,
		subtitle_language = COALESCE(excluded.subtitle_language, subtitle_language)`,
		userID, id, c.AudioLang, c.AudioTitle, c.SubtitleLang, c.SubtitleTitle, c.SubtitleForced)
	return err
}
