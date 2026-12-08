-- +goose Up
-- Notifications are shown in each administrator's language (USER-24): title and message are
-- the English text with {name} placeholders, and args holds the values (a JSON object, '' for
-- none), so the text is translated when it's listed or mailed.
ALTER TABLE notifications ADD COLUMN args TEXT NOT NULL DEFAULT '';

-- +goose Down
ALTER TABLE notifications DROP COLUMN args;
