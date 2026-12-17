package scanner

import (
	"os"
	"path/filepath"
	"testing"

	"marquee/internal/library"
)

// An album cover read from a song file follows the album when that song goes: another song
// with a cover is read instead, and with none left the cover goes.
func TestEmbeddedCoverOutlivesItsSong(t *testing.T) {
	e := newEnv(t)
	e.touch("music/Weezer/Blue/Weezer|Blue|1|Jonas +pic.flac")
	e.touch("music/Weezer/Blue/Weezer|Blue|2|No One Else +pic.flac")
	l := e.lib("Music", library.Music, "music")
	e.scan(l)
	// A song without a cover, added once the album has one.
	e.touch("music/Weezer/Blue/Weezer|Blue|3|Buddy Holly.flac")
	e.scan(l)

	cover := func() (string, bool) {
		var p string
		err := e.db.QueryRow(`SELECT local_path FROM artwork WHERE source = 'embedded' AND selected = 1`).Scan(&p)
		return p, err == nil
	}
	first, ok := cover()
	if !ok {
		t.Fatal("no embedded cover")
	}
	os.Remove(first)
	e.scan(l)
	second, ok := cover()
	if !ok || second == first || filepath.Base(second) == "Weezer|Blue|3|Buddy Holly.flac" {
		t.Fatalf("cover after its song went = %q (%v), was %q", second, ok, first)
	}
	if _, err := os.Stat(second); err != nil {
		t.Fatalf("cover reads a missing file: %v", err)
	}

	os.Remove(second)
	e.scan(l)
	if n := e.count(`SELECT COUNT(*) FROM artwork WHERE source = 'embedded'`); n != 0 {
		t.Errorf("embedded covers left with no song to read them from: %d", n)
	}
	if n := e.count(`SELECT COUNT(*) FROM items WHERE type = 'album'`); n != 1 {
		t.Errorf("albums = %d", n)
	}
}
