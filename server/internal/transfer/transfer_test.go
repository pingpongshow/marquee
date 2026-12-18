package transfer

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"testing"

	"marquee/internal/db"
)

func put(t *testing.T, dir, rel, body string) {
	t.Helper()
	p := filepath.Join(dir, filepath.FromSlash(rel))
	os.MkdirAll(filepath.Dir(p), 0o755)
	if err := os.WriteFile(p, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
}

// server is a config folder with a database (one user, one library) and files of each part.
func server(t *testing.T) *Service {
	t.Helper()
	dir := t.TempDir()
	d, err := db.Open(context.Background(), filepath.Join(dir, "marquee.db"), filepath.Join(dir, "backups"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { d.Close() })
	media := filepath.Join(dir, "media-here")
	os.MkdirAll(media, 0o755)
	for _, q := range []string{
		`INSERT INTO users(id, username, display_name) VALUES (1, 'stephen', 'Stephen')`,
		`INSERT INTO libraries(id, name, type) VALUES (1, 'Music', 'music')`,
		`INSERT INTO library_paths(library_id, path) VALUES (1, '` + media + `'), (1, '/nowhere/music')`,
	} {
		if _, err := d.Exec(q); err != nil {
			t.Fatal(q, err)
		}
	}
	put(t, dir, "avatars/1.jpg", "face")
	put(t, dir, "subtitles/1/en.srt", "1\n00:00:01,000 --> 00:00:02,000\nhi\n")
	put(t, dir, "cache/images/uploads/7-poster.jpg", "mine")
	put(t, dir, "cache/images/resized/ab/x_300.jpg", "art")
	put(t, dir, "cache/trickplay/9/0.jpg", "preview")
	put(t, dir, "logs/marquee.log", "log")
	put(t, dir, "plex-import/state.json", "{}")
	return &Service{DB: d, ConfigDir: dir, Version: "1.17.4", ServerName: func() string { return "DingDong" }}
}

func export(t *testing.T, s *Service, parts ...string) []byte {
	t.Helper()
	rc, name, err := s.Export(context.Background(), parts)
	if err != nil {
		t.Fatal(err)
	}
	defer rc.Close()
	data, err := io.ReadAll(rc)
	if err != nil {
		t.Fatal(err)
	}
	if filepath.Ext(name) != ".zip" {
		t.Errorf("name %q", name)
	}
	return data
}

func entries(t *testing.T, data []byte) []string {
	zr, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		t.Fatal(err)
	}
	var out []string
	for _, f := range zr.File {
		out = append(out, f.Name)
	}
	return out
}

func TestPartsAndExportChoice(t *testing.T) {
	s := server(t)
	sizes := map[string]int64{}
	for _, p := range s.Parts() {
		sizes[p.ID] = p.Size
		if p.Required != (p.ID == Essentials) {
			t.Errorf("%s required = %v", p.ID, p.Required)
		}
	}
	if sizes[Previews] != int64(len("preview")) || sizes[Artwork] != 3 || sizes[Logs] != 3 || sizes[Essentials] < 1000 {
		t.Errorf("sizes: %v", sizes)
	}

	// Only what's needed.
	got := entries(t, export(t, s))
	want := []string{"manifest.json", "marquee.db", "config/avatars/1.jpg", "config/cache/images/uploads/7-poster.jpg", "config/subtitles/1/en.srt"}
	for _, w := range want {
		if !slices.Contains(got, w) {
			t.Errorf("essentials export lacks %s: %v", w, got)
		}
	}
	for _, n := range got {
		if n == "config/cache/trickplay/9/0.jpg" || n == "config/logs/marquee.log" || n == "config/cache/images/resized/ab/x_300.jpg" || n == "config/plex-import/state.json" {
			t.Errorf("essentials export has %s", n)
		}
	}
	// Everything.
	got = entries(t, export(t, s, PartIDs...))
	for _, w := range []string{"config/cache/trickplay/9/0.jpg", "config/logs/marquee.log", "config/cache/images/resized/ab/x_300.jpg"} {
		if !slices.Contains(got, w) {
			t.Errorf("full export lacks %s", w)
		}
	}
	if m, _ := filepath.Glob(filepath.Join(s.ConfigDir, ".export-*.db")); len(m) != 0 {
		t.Errorf("database copy left behind: %v", m)
	}
}

// An export restores on a new server: files go back, the database waits for the restart,
// and missing library folders are pointed out.
func TestRestoreRoundTrip(t *testing.T) {
	ctx := context.Background()
	old := server(t)
	data := export(t, old, Previews)

	dir := t.TempDir()
	s := &Service{ConfigDir: dir}
	if _, err := s.Check(ctx); !errors.Is(err, ErrNoneWaiting) {
		t.Fatalf("nothing waiting: %v", err)
	}
	p, err := s.Upload(ctx, bytes.NewReader(data))
	if err != nil {
		t.Fatal(err)
	}
	if p.Manifest.ServerName != "DingDong" || p.Users != 1 || len(p.Libraries) != 1 || !slices.Equal(p.Manifest.Parts, []string{Essentials, Previews}) {
		t.Fatalf("preview: %+v", p)
	}
	found := map[string]bool{}
	for _, f := range p.Libraries[0].Folders {
		found[f.Path] = f.Found
	}
	if !found[filepath.Join(old.ConfigDir, "media-here")] || found["/nowhere/music"] {
		t.Errorf("folders: %v", found)
	}
	if err := s.Apply(ctx); err != nil {
		t.Fatal(err)
	}
	for _, rel := range []string{"avatars/1.jpg", "subtitles/1/en.srt", "cache/images/uploads/7-poster.jpg", "cache/trickplay/9/0.jpg"} {
		if _, err := os.Stat(filepath.Join(dir, rel)); err != nil {
			t.Errorf("not restored: %s", rel)
		}
	}
	if _, err := os.Stat(filepath.Join(dir, "logs/marquee.log")); err == nil {
		t.Error("logs weren't exported but were restored")
	}
	if v, err := db.SchemaVersion(db.PendingRestorePath(dir)); err != nil || v == 0 {
		t.Errorf("database not waiting for the restart: %v %v", v, err)
	}
	if _, err := s.Check(ctx); !errors.Is(err, ErrNoneWaiting) {
		t.Errorf("export kept after restoring: %v", err)
	}
}

// A zip that isn't an export, one from a newer Marquee, and entries outside the config
// folder are refused or left out.
func TestRestoreRefuses(t *testing.T) {
	ctx := context.Background()
	s := &Service{ConfigDir: t.TempDir()}
	if _, err := s.Upload(ctx, bytes.NewReader([]byte("not a zip"))); !errors.Is(err, ErrNotExport) {
		t.Errorf("junk: %v", err)
	}
	newer := func(m Manifest, extra string) []byte {
		var b bytes.Buffer
		zw := zip.NewWriter(&b)
		w, _ := zw.Create(manifestEntry)
		json.NewEncoder(w).Encode(m)
		w, _ = zw.Create(dbEntry)
		w.Write([]byte("x"))
		if extra != "" {
			w, _ = zw.Create(extra)
			w.Write([]byte("evil"))
		}
		zw.Close()
		return b.Bytes()
	}
	if _, err := s.Upload(ctx, bytes.NewReader(newer(Manifest{Format: 1, Schema: 1 << 40}, ""))); !errors.Is(err, ErrNewer) {
		t.Errorf("newer schema: %v", err)
	}
	if _, err := s.Upload(ctx, bytes.NewReader(newer(Manifest{Format: 2}, ""))); !errors.Is(err, ErrNewer) {
		t.Errorf("newer format: %v", err)
	}
	if PartOf("../etc/passwd") != "" || PartOf("marquee.db") != "" || PartOf("cache/x.db-wal") != "" {
		t.Error("PartOf accepts files it mustn't")
	}
}
