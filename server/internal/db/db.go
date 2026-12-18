// Package db opens the SQLite database and applies migrations.
package db

import (
	"context"
	"database/sql"
	"embed"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"time"

	"github.com/pressly/goose/v3"
	_ "modernc.org/sqlite"
)

//go:embed migrations/*.sql
var migrations embed.FS

// Open opens (creating if needed) the database at path, backs it up if migrations are
// pending, and migrates it to the latest schema.
func Open(ctx context.Context, path, backupDir string) (*sql.DB, error) {
	// WAL for concurrent readers during writes; busy_timeout so writers queue instead of failing.
	dsn := "file:" + path + "?_pragma=journal_mode(WAL)&_pragma=busy_timeout(10000)" +
		"&_pragma=foreign_keys(1)&_pragma=synchronous(NORMAL)&_txlock=immediate"
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, err
	}
	if err := db.PingContext(ctx); err != nil {
		db.Close()
		return nil, fmt.Errorf("open database: %w", err)
	}
	if err := migrate(ctx, db, backupDir); err != nil {
		db.Close()
		return nil, err
	}
	return db, nil
}

func migrate(ctx context.Context, db *sql.DB, backupDir string) error {
	goose.SetBaseFS(migrations)
	goose.SetLogger(goose.NopLogger())
	if err := goose.SetDialect("sqlite3"); err != nil {
		return err
	}
	current, err := goose.GetDBVersionContext(ctx, db)
	if err != nil {
		return fmt.Errorf("read schema version: %w", err)
	}
	all, err := goose.CollectMigrations("migrations", 0, goose.MaxVersion)
	if err != nil {
		return err
	}
	latest, err := all.Last()
	if err != nil {
		return err
	}
	if current >= latest.Version {
		return nil
	}
	if current > 0 {
		name := fmt.Sprintf("pre-migration-v%d-%s.db", current, time.Now().UTC().Format("20060102-150405"))
		if err := Backup(ctx, db, filepath.Join(backupDir, name)); err != nil {
			return fmt.Errorf("pre-migration backup: %w", err)
		}
	}
	slog.Info("migrating database", "from", current, "to", latest.Version)
	if err := goose.UpContext(ctx, db, "migrations"); err != nil {
		return fmt.Errorf("migrate: %w", err)
	}
	return nil
}

// Backup writes a consistent snapshot of the live database to dest.
func Backup(ctx context.Context, db *sql.DB, dest string) error {
	if err := os.MkdirAll(filepath.Dir(dest), 0o755); err != nil {
		return err
	}
	_, err := db.ExecContext(ctx, "VACUUM INTO ?", dest)
	return err
}

// PendingRestorePath is where a backup chosen for restore waits for the next start.
func PendingRestorePath(configDir string) string {
	return filepath.Join(configDir, "restore-pending.db")
}

// ApplyPendingRestore swaps in a staged backup before the database is opened. The
// current database is kept in backupDir as a pre-restore backup.
func ApplyPendingRestore(dbPath, configDir, backupDir string) error {
	pending := PendingRestorePath(configDir)
	if _, err := os.Stat(pending); err != nil {
		return nil
	}
	if err := os.MkdirAll(backupDir, 0o755); err != nil {
		return err
	}
	if _, err := os.Stat(dbPath); err == nil {
		// Fold the WAL into the old database before moving it aside.
		if old, err := sql.Open("sqlite", "file:"+dbPath); err == nil {
			old.Exec("PRAGMA wal_checkpoint(TRUNCATE)")
			old.Close()
		}
		keep := filepath.Join(backupDir, "pre-restore-"+time.Now().UTC().Format("20060102-150405")+".db")
		if err := os.Rename(dbPath, keep); err != nil {
			return err
		}
	}
	os.Remove(dbPath + "-wal")
	os.Remove(dbPath + "-shm")
	if err := os.Rename(pending, dbPath); err != nil {
		return err
	}
	slog.Info("restored database from backup")
	return nil
}

// ReapplySubtitleLanguages gives a file's subtitle tracks without a language the languages read
// from their text before (PLAY-20), after a rescan wrote them again: embedded tracks while the
// video file is the same, subtitle files (path → size and time) while they are.
func ReapplySubtitleLanguages(ctx context.Context, q interface {
	ExecContext(context.Context, string, ...any) (sql.Result, error)
}, fileID int64, sidecars map[string][2]int64) error {
	if _, err := q.ExecContext(ctx, `UPDATE streams SET language = (SELECT d.language FROM subtitle_languages d JOIN media_files f ON f.id = d.file_id
			WHERE d.file_id = streams.file_id AND d.stream_key = 's:' || streams.stream_index AND d.size = f.size AND d.mtime = f.mtime),
		language_detected = 1
		WHERE file_id = ? AND kind = 'subtitle' AND external_path IS NULL AND COALESCE(language, '') IN ('', 'und') AND EXISTS (
			SELECT 1 FROM subtitle_languages d JOIN media_files f ON f.id = d.file_id WHERE d.file_id = streams.file_id
			AND d.stream_key = 's:' || streams.stream_index AND d.size = f.size AND d.mtime = f.mtime AND d.language IS NOT NULL)`, fileID); err != nil {
		return err
	}
	for path, st := range sidecars {
		if _, err := q.ExecContext(ctx, `UPDATE streams SET language = (SELECT language FROM subtitle_languages
				WHERE file_id = ?1 AND stream_key = 'x:' || ?2 AND size = ?3 AND mtime = ?4), language_detected = 1
			WHERE file_id = ?1 AND kind = 'subtitle' AND external_path = ?2 AND COALESCE(language, '') IN ('', 'und') AND EXISTS (
				SELECT 1 FROM subtitle_languages WHERE file_id = ?1 AND stream_key = 'x:' || ?2 AND size = ?3 AND mtime = ?4 AND language IS NOT NULL)`,
			fileID, path, st[0], st[1]); err != nil {
			return err
		}
	}
	return nil
}

// ReapplySpokenLanguages gives a file's audio streams without a language the languages
// Soundprint heard on them before (PLAY-19), after a rescan wrote the streams again, while the
// file is the same (its size and time).
func ReapplySpokenLanguages(ctx context.Context, q interface {
	ExecContext(context.Context, string, ...any) (sql.Result, error)
}, fileID int64) error {
	_, err := q.ExecContext(ctx, `UPDATE streams SET language = (SELECT d.language FROM spoken_languages d JOIN media_files f ON f.id = d.file_id
			WHERE d.file_id = streams.file_id AND d.stream_index = streams.stream_index AND d.size = f.size AND d.mtime = f.mtime),
		language_detected = 1
		WHERE file_id = ? AND kind = 'audio' AND COALESCE(language, '') IN ('', 'und') AND EXISTS (SELECT 1 FROM spoken_languages d
			JOIN media_files f ON f.id = d.file_id WHERE d.file_id = streams.file_id AND d.stream_index = streams.stream_index
			AND d.size = f.size AND d.mtime = f.mtime AND d.language IS NOT NULL)`, fileID)
	return err
}

// SchemaVersion is the schema version of the database file at path (0 for none), read
// without changing it.
func SchemaVersion(path string) (int64, error) {
	d, err := sql.Open("sqlite", "file:"+path+"?mode=ro")
	if err != nil {
		return 0, err
	}
	defer d.Close()
	var v sql.NullInt64
	if err := d.QueryRow(`SELECT MAX(version_id) FROM goose_db_version WHERE is_applied = 1`).Scan(&v); err != nil {
		return 0, err
	}
	return v.Int64, nil
}

// LatestSchema is the schema version this build migrates databases to.
func LatestSchema() (int64, error) {
	goose.SetBaseFS(migrations)
	all, err := goose.CollectMigrations("migrations", 0, goose.MaxVersion)
	if err != nil {
		return 0, err
	}
	last, err := all.Last()
	if err != nil {
		return 0, err
	}
	return last.Version, nil
}
