package api

import (
	"context"
	"database/sql"
	"log/slog"
	"strconv"
	"time"

	"marquee/internal/netclass"
	"marquee/internal/playback"
	"marquee/internal/probe"
)

// A library film plays its copy on demand instead when none of the library's files has audio
// in the person's language and that copy does (LIVE-6, PLAY-8): a Japanese-only file, say,
// with an English copy on the person's VOD source. The library item stays what's playing:
// progress, history and watch state count for it.

// standInLanguage is the language a person wants to hear: their audio language, else English.
func standInLanguage(pref string) string {
	if pref == "" {
		return "eng"
	}
	return pref
}

// libraryLacksLanguage reports whether a film's available files have audio tracks in known
// languages, none of them lang. Tracks that don't say their language could be in it, so a
// film whose tracks all don't say doesn't count.
func (h *Handlers) libraryLacksLanguage(ctx context.Context, itemID int64, lang string) (bool, error) {
	rows, err := h.DB.QueryContext(ctx, `SELECT COALESCE(st.language, '') FROM streams st
		JOIN media_files f ON f.id = st.file_id AND f.available = 1 JOIN media_versions v ON v.id = f.version_id
		WHERE v.item_id = ? AND st.kind = 'audio'`, itemID)
	if err != nil {
		return false, err
	}
	defer rows.Close()
	known := false
	for rows.Next() {
		var l string
		if err := rows.Scan(&l); err != nil {
			return false, err
		}
		if playback.SameLanguage(l, lang) {
			return false, nil
		}
		if l != "" && l != "und" {
			known = true
		}
	}
	return known, rows.Err()
}

func hasLanguage(langs []string, lang string) bool {
	for _, l := range langs {
		if playback.SameLanguage(l, lang) {
			return true
		}
	}
	return false
}

// vodStandIn starts a library film's copy on demand in its place when it should play instead
// (see above). nil when it doesn't apply or didn't start: the library's copy plays then.
// Asking for a file or an audio track, or having one remembered for the film, plays the
// library's copy.
func (h *Handlers) vodStandIn(ctx context.Context, b PlaybackRequest, r playback.Request) *playback.Session {
	if h.VOD == nil || h.Playback == nil || r.Preload || r.FileID > 0 || r.AudioStreamID > 0 {
		return nil
	}
	var title, typ, extra string
	var tmdb sql.NullString
	if err := h.DB.QueryRowContext(ctx, `SELECT i.title, i.type, COALESCE(i.extra_type, ''),
		(SELECT x.value FROM external_ids x WHERE x.item_id = i.id AND x.provider = 'tmdb' LIMIT 1) FROM items i WHERE i.id = ?`,
		r.ItemID).Scan(&title, &typ, &extra, &tmdb); err != nil || typ != "movie" || extra != "" {
		return nil
	}
	tmdbID, _ := strconv.Atoi(tmdb.String)
	if tmdbID <= 0 {
		return nil
	}
	var remembered sql.NullString
	h.DB.QueryRowContext(ctx, `SELECT audio_language FROM user_item_state WHERE user_id = ? AND item_id = ?`, r.UserID, r.ItemID).Scan(&remembered)
	if remembered.String != "" {
		return nil
	}
	lang := standInLanguage(r.UserAudioLang)
	if lacks, err := h.libraryLacksLanguage(ctx, r.ItemID, lang); err != nil || !lacks {
		return nil
	}
	s, maxRating, authed, allowed := h.vodSession(ctx)
	if !authed || !allowed {
		return nil
	}
	if requestInfo(ctx).Class == netclass.Remote && !(s.User.IsAdmin || s.User.Restrictions.RemoteAllowed()) {
		return nil
	}
	ids, err := h.VOD.MoviesForTMDB(ctx, tmdbID)
	if err != nil {
		return nil
	}
	for _, id := range ids {
		m, err := h.vodMovie(ctx, s, maxRating, id)
		if err != nil || m == nil {
			continue
		}
		link, ua, hls := h.VOD.PlayLink(*m)
		if hls {
			continue // a playlist source: its audio can't be read ahead
		}
		redact := func(msg string) string { return h.VOD.Redact(m.SourceID, msg) }
		langs, known, err := h.VOD.MovieAudio(ctx, id)
		if err != nil {
			continue
		}
		var res *probe.Result
		if !known {
			h.yieldForVOD(ctx, m.SourceID)
			pctx, cancel := context.WithTimeout(ctx, 12*time.Second)
			res, err = h.Playback.ProbeRemoteFile(pctx, link, ua, redact)
			cancel()
			if err != nil {
				slog.Info("couldn't read the audio of a film on demand", "title", m.Title, "err", redact(err.Error()))
				continue
			}
			langs = playback.AudioLanguages(res)
			if err := h.VOD.StoreMovieAudio(ctx, id, langs); err != nil {
				slog.Warn("keeping a film's audio languages", "movie", id, "err", err)
			}
		}
		if !hasLanguage(langs, lang) {
			continue
		}
		profile := b.Profile
		opts := vodPlayOptions{Profile: &profile, MaxBitrateKbps: b.MaxBitrateKbps, AudioLang: lang, MovieID: id, ItemID: r.ItemID,
			Probe: res, Context: r.Context}
		start := r.StartMS
		if start < 0 {
			var off sql.NullInt64
			h.DB.QueryRowContext(ctx, `SELECT view_offset_ms FROM user_item_state WHERE user_id = ? AND item_id = ?`, r.UserID, r.ItemID).Scan(&off)
			start = off.Int64
		}
		ps, unavailable, badGateway, err := h.startVodFile(ctx, s, "film", title, link, ua, start, m.SourceID, opts)
		switch {
		case err != nil:
			slog.Warn("the copy on demand didn't start; playing the library's", "title", m.Title, "err", err)
			return nil
		case unavailable != nil:
			slog.Info("the copy on demand didn't start; playing the library's", "title", m.Title, "why", unavailable.Message)
			return nil
		case badGateway != nil:
			slog.Info("the copy on demand didn't start; playing the library's", "title", m.Title, "why", badGateway.Message)
			continue
		}
		slog.Info("playing the copy on demand: the library's has no audio in the person's language",
			"title", m.Title, "user", s.User.DisplayName, "language", lang)
		return ps
	}
	return nil
}
