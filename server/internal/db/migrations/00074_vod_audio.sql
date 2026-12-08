-- +goose Up
-- The languages of a film on demand's audio tracks, read when its file is probed (LIVE-6, PLAY-8):
-- a library film with no audio in someone's language plays the copy on demand that has it.
-- languages is a comma-separated list in track order, ISO 639-2 ("" for a track that doesn't
-- say).
CREATE TABLE vod_audio (
    movie_id   INTEGER PRIMARY KEY REFERENCES vod_movies(id) ON DELETE CASCADE,
    languages  TEXT NOT NULL,
    checked_at TEXT NOT NULL
);

-- +goose Down
DROP TABLE vod_audio;
