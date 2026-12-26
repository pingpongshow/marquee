// Package plays tells one play of a film or episode from the next (ADM-4). Every session has
// its own row in play_history, but one that carries on an unfinished film or episode belongs to
// the same play: only starting it again after it was watched to the end is another. Music isn't
// joined up: every row is a play.
package plays

import (
	"context"
	"database/sql"
	"errors"
	"time"
)

// Key is what a play_history row h counts as: the rows of one play share it.
const Key = `COALESCE(h.play_id, h.id)`

// DB is a database or a transaction.
type DB interface {
	ExecContext(ctx context.Context, query string, args ...any) (sql.Result, error)
	QueryRowContext(ctx context.Context, query string, args ...any) *sql.Row
}

// Continues finds the person's play that a session starting at the time given carries on: its
// key, or 0 when the session starts a new play. finished says the play had already been watched
// to the end, which one starting past the end (atEnd: the credits, after a change of quality,
// say) still belongs to.
func Continues(ctx context.Context, db DB, userID, itemID int64, at time.Time, atEnd bool) (key int64, finished bool, err error) {
	err = db.QueryRowContext(ctx, `SELECT `+Key+`,
			EXISTS (SELECT 1 FROM play_history f WHERE f.finished = 1 AND (f.id = `+Key+` OR f.play_id = `+Key+`))
		FROM play_history h JOIN items i ON i.id = h.item_id AND i.type IN ('movie', 'episode') AND i.extra_type IS NULL
		WHERE h.item_id = ? AND h.user_id = ? AND h.started_at <= ? ORDER BY h.started_at DESC, h.id DESC LIMIT 1`,
		itemID, userID, at.UTC().Format("2006-01-02T15:04:05.000Z")).Scan(&key, &finished)
	if errors.Is(err, sql.ErrNoRows) {
		return 0, false, nil
	}
	if err != nil {
		return 0, false, err
	}
	if finished && !atEnd {
		return 0, false, nil
	}
	return key, finished, nil
}

// Finish marks the person's latest play of a film or episode watched to the end, as when they
// mark it watched by hand: the next session is a new play.
func Finish(ctx context.Context, db DB, userID, itemID int64) error {
	_, err := db.ExecContext(ctx, `UPDATE play_history SET finished = 1 WHERE id = (SELECT h.id FROM play_history h
		JOIN items i ON i.id = h.item_id AND i.type IN ('movie', 'episode') AND i.extra_type IS NULL
		WHERE h.item_id = ? AND h.user_id = ? ORDER BY h.started_at DESC, h.id DESC LIMIT 1)`, itemID, userID)
	return err
}

// ID is a key as play_history.play_id stores it: NULL for the row that starts a play.
func ID(key int64) any {
	if key == 0 {
		return nil
	}
	return key
}
