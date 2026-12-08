package playback

import (
	"context"
	"path/filepath"
	"testing"

	"marquee/internal/db"
)

// Of a film's files, the one with audio in the person's language plays (a version saved for
// its language), even when another is bigger; without a language, the biggest (LIVE-6).
func TestFileWithThePersonsLanguagePlays(t *testing.T) {
	dir := t.TempDir()
	database, err := db.Open(context.Background(), filepath.Join(dir, "t.db"), filepath.Join(dir, "b"))
	if err != nil {
		t.Fatal(err)
	}
	defer database.Close()
	exec := func(q string, args ...any) int64 {
		t.Helper()
		res, err := database.Exec(q, args...)
		if err != nil {
			t.Fatal(err)
		}
		id, _ := res.LastInsertId()
		return id
	}
	lib := exec(`INSERT INTO libraries (name, type) VALUES ('Movies', 'movies')`)
	item := exec(`INSERT INTO items (library_id, type, title, sort_title) VALUES (?, 'movie', 'Film', 'Film')`, lib)
	file := func(name string, height int, lang string) int64 {
		v := exec(`INSERT INTO media_versions (item_id) VALUES (?)`, item)
		f := exec(`INSERT INTO media_files (version_id, library_id, path, size, mtime, duration_ms, height, available) VALUES (?, ?, ?, 1, 1, 1000000, ?, 1)`,
			v, lib, filepath.Join(dir, name), height)
		exec(`INSERT INTO streams (file_id, kind, codec, language, stream_index) VALUES (?, 'audio', 'aac', ?, 1)`, f, lang)
		return f
	}
	big := file("film.mkv", 2160, "jpn")
	english := file("film {edition-English}.mkv", 1080, "en")
	m := &Manager{DB: database}
	pick := func(lang string) int64 {
		s := &Session{ItemID: item}
		if err := m.load(context.Background(), s, Request{ItemID: item, StartMS: -1, UserAudioLang: lang}); err != nil {
			t.Fatal(err)
		}
		return s.FileID
	}
	if got := pick("eng"); got != english {
		t.Errorf("English wanted: file %d, want %d", got, english)
	}
	if got := pick("jpn"); got != big {
		t.Errorf("Japanese wanted: file %d, want %d", got, big)
	}
	if got := pick(""); got != big {
		t.Errorf("no language: file %d, want the biggest %d", got, big)
	}
}
