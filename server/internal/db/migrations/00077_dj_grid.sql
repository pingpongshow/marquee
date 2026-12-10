-- +goose Up
-- A person's beat grid correction from the DJ app's track prep (DJ-6): a steady tempo for the
-- whole track in place of the analysed one, and where a downbeat falls. NULL: the analysis's.
ALTER TABLE dj_user_cues ADD COLUMN grid_bpm REAL;
ALTER TABLE dj_user_cues ADD COLUMN grid_downbeat_ms REAL;

-- +goose Down
ALTER TABLE dj_user_cues DROP COLUMN grid_downbeat_ms;
ALTER TABLE dj_user_cues DROP COLUMN grid_bpm;
