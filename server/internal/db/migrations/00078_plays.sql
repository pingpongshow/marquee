-- +goose Up
-- One play of a film or episode can take several sessions (paused and resumed later, a change
-- of quality, another device), each with its own history row. play_id is the first row of the
-- play a row carries on, NULL for a row that starts one (and for all music, where every row is
-- a play). finished marks the row in which the film or episode was watched to the end; the next
-- session after that starts a new play.
ALTER TABLE play_history ADD COLUMN play_id INTEGER;
ALTER TABLE play_history ADD COLUMN finished INTEGER NOT NULL DEFAULT 0;
CREATE INDEX play_history_play ON play_history(play_id) WHERE play_id IS NOT NULL;

-- The history so far. Plays from Plex and offline ones are only recorded once watched.
UPDATE play_history SET finished = 1 WHERE item_id IN (SELECT id FROM items WHERE type IN ('movie', 'episode') AND extra_type IS NULL)
    AND (source IN ('plex', 'offline') OR position_ms >= 0.9 * (SELECT duration_ms FROM items WHERE id = item_id AND duration_ms > 0));
UPDATE play_history SET play_id = p.first FROM (
    SELECT id, FIRST_VALUE(id) OVER (PARTITION BY user_id, item_id, n ORDER BY started_at, id) AS first FROM (
        SELECT h.id, h.user_id, h.item_id, h.started_at, COALESCE(SUM(h.finished) OVER (PARTITION BY h.user_id, h.item_id
            ORDER BY h.started_at, h.id ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING), 0) AS n
        FROM play_history h JOIN items i ON i.id = h.item_id AND i.type IN ('movie', 'episode') AND i.extra_type IS NULL
        WHERE h.user_id IS NOT NULL)) p
    WHERE p.id = play_history.id AND p.first != play_history.id;

-- Notices from the music player that aren't failures: playback carried on (ADM-11).
DELETE FROM playback_errors WHERE message LIKE 'Music: slow connection; lighter quality from here%'
    OR message LIKE 'Music: stream lost; playing on from memory%';

-- +goose Down
DROP INDEX play_history_play;
ALTER TABLE play_history DROP COLUMN finished;
ALTER TABLE play_history DROP COLUMN play_id;
