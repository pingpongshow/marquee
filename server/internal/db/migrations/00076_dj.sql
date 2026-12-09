-- +goose Up
-- Full-track DJ analysis per track (DJ-2), for the Marquee DJ app. Re-analysed when the file
-- or the analysis version changes. Loudness comes from media_files.track_gain_db (MUSIC-9).
CREATE TABLE dj_analysis (
    item_id        INTEGER PRIMARY KEY REFERENCES items(id) ON DELETE CASCADE,
    file_id        INTEGER NOT NULL REFERENCES media_files(id) ON DELETE CASCADE,
    version        TEXT NOT NULL,          -- the analysis id Soundprint reports: a new one re-analyses
    bpm            REAL,
    bpm_confidence REAL,
    beat_grid      TEXT,                   -- JSON {firstBeatMs, firstDownbeatMs, beatsPerBar, segments: [{startMs, bpm}]}
    musical_key    TEXT,                   -- e.g. "A minor"
    camelot        TEXT,                   -- e.g. "8A"
    key_confidence REAL,
    energy         REAL,                   -- 0–1 for the whole track (raw, compared across the library when read)
    energy_curve   BLOB,                   -- float32 little-endian, one raw value per bar
    sections       TEXT,                   -- JSON [{startMs, endMs, kind, bars}]
    vocals         TEXT,                   -- JSON [{startMs, endMs}]
    cue_points     TEXT,                   -- JSON suggested mix points [{ms, kind}]
    error          TEXT,                   -- failed (kept so the file isn't retried every run)
    analyzed_at    TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now'))
);
CREATE INDEX dj_analysis_bpm ON dj_analysis(bpm);
CREATE INDEX dj_analysis_camelot ON dj_analysis(camelot);

-- A person's own hot cues, loops and beat-grid nudges (DJ-6). Kept when DJ analysis data is
-- deleted: they're the person's work.
CREATE TABLE dj_user_cues (
    user_id        INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    item_id        INTEGER NOT NULL REFERENCES items(id) ON DELETE CASCADE,
    file_id        INTEGER NOT NULL,       -- the file the cues were set on (a replaced file may move them)
    cues           TEXT NOT NULL,          -- JSON [{slot, ms, kind, lengthBeats, colour, name}]
    grid_offset_ms REAL NOT NULL DEFAULT 0,
    updated_at     TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%fZ', 'now')),
    PRIMARY KEY (user_id, item_id)
);

-- +goose Down
DROP TABLE dj_user_cues;
DROP TABLE dj_analysis;
