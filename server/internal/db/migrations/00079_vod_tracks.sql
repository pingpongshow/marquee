-- +goose Up
-- The audio and subtitles someone last chose for a film on demand, or for a show on demand
-- (every episode follows it), as user_item_state keeps them for the library (PLAY-8, LIVE-6).
-- Languages are ISO 639-2; "und" is a track that doesn't say, "off" subtitles turned off.
CREATE TABLE vod_track_choices (
    user_id           INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    movie_id          INTEGER REFERENCES vod_movies(id) ON DELETE CASCADE,
    series_id         INTEGER REFERENCES vod_series(id) ON DELETE CASCADE,
    audio_language    TEXT,
    audio_title       TEXT,
    subtitle_language TEXT,
    subtitle_title    TEXT,
    subtitle_forced   INTEGER,
    CHECK ((movie_id IS NULL) <> (series_id IS NULL))
);
CREATE UNIQUE INDEX vod_track_choices_movie ON vod_track_choices(user_id, movie_id) WHERE movie_id IS NOT NULL;
CREATE UNIQUE INDEX vod_track_choices_series ON vod_track_choices(user_id, series_id) WHERE series_id IS NOT NULL;

-- +goose Down
DROP TABLE vod_track_choices;
