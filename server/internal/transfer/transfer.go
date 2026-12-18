// Package transfer moves a Marquee server to a new install (ADM-3): an export holds the
// database and the config folder's files that matter, plus the parts an administrator
// chooses of those a new server would rebuild (caches, seek previews, backups, logs); a new
// server restores it during setup.
package transfer

import (
	"archive/zip"
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log/slog"
	"os"
	"path"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"

	"marquee/internal/db"
	"marquee/internal/i18n"
)

// Parts of an export. Essentials are always included.
const (
	Essentials   = "essentials"
	Artwork      = "artwork"
	Previews     = "previews"
	Fingerprints = "fingerprints"
	Caches       = "caches"
	Backups      = "backups"
	Logs         = "logs"
)

// PartIDs lists the parts in the order they're shown.
var PartIDs = []string{Essentials, Artwork, Previews, Fingerprints, Caches, Backups, Logs}

// Format is the export layout version; a newer one can't be read.
const Format = 1

// LinkTTL is how long an export link works.
const LinkTTL = time.Hour

var (
	ErrNotExport   = errors.New(i18n.K("this file isn't a Marquee export"))
	ErrNewer       = errors.New(i18n.K("this export was made by a newer version of Marquee: update this server first"))
	ErrNoneWaiting = errors.New(i18n.K("no export is waiting to be restored"))
)

// dbEntry and filesDir are where the database and the config folder's files go in an export.
const (
	dbEntry       = "marquee.db"
	manifestEntry = "manifest.json"
	filesDir      = "config/"
)

// uploadName is an uploaded export's name in the config folder; an export copied there by
// hand keeps its own name (marquee-export-….zip).
const uploadName = "marquee-export-upload.zip"

// checkName is the waiting export's database, taken out to be checked and then restored.
const checkName = "restore-check.db"

// PartOf is the export part a file in the config folder belongs to (rel uses forward
// slashes), or "" for files never exported (the database, which is copied consistently on
// its own, and Marquee's working files).
func PartOf(rel string) string {
	if strings.HasSuffix(rel, "-wal") || strings.HasSuffix(rel, "-shm") || strings.HasSuffix(rel, ".tmp") {
		return ""
	}
	has := func(dirs ...string) bool {
		for _, d := range dirs {
			if strings.HasPrefix(rel, d) {
				return true
			}
		}
		return false
	}
	switch {
	case has("avatars/", "appearance/", "subtitles/", "cache/images/uploads/"):
		return Essentials
	case has("cache/images/", "cache/plex-artwork/", "cache/vod-images/", "cache/livetv-logos/"):
		return Artwork
	case has("cache/trickplay/"):
		return Previews
	case has("cache/fingerprints/"):
		return Fingerprints
	case has("cache/"):
		return Caches
	case has("backups/"):
		return Backups
	case has("logs/"):
		return Logs
	}
	return ""
}

// Part is one part of an export, with its size on disk.
type Part struct {
	ID       string
	Size     int64
	Required bool
}

// Manifest describes an export.
type Manifest struct {
	Format     int       `json:"format"`
	Version    string    `json:"version"`
	Schema     int64     `json:"schema"`
	CreatedAt  time.Time `json:"createdAt"`
	ServerName string    `json:"serverName"`
	Parts      []string  `json:"parts"`
}

// Service makes exports and restores them.
type Service struct {
	DB         *sql.DB
	ConfigDir  string
	Version    string
	ServerName func() string

	mu      sync.Mutex
	links   map[string]link
	checked *Preview // the waiting export, once checked
	key     string   // which file checked describes (name, size and time)
}

type link struct {
	parts   []string
	expires time.Time
}

// Parts returns every part with its size now.
func (s *Service) Parts() []Part {
	sizes := map[string]int64{}
	for _, f := range []string{"marquee.db", "marquee.db-wal"} {
		if fi, err := os.Stat(filepath.Join(s.ConfigDir, f)); err == nil {
			sizes[Essentials] += fi.Size()
		}
	}
	s.walk(func(rel string, part string, fi fs.FileInfo) error {
		sizes[part] += fi.Size()
		return nil
	})
	out := make([]Part, len(PartIDs))
	for i, id := range PartIDs {
		out[i] = Part{ID: id, Size: sizes[id], Required: id == Essentials}
	}
	return out
}

// walk calls fn for each exportable file in the config folder, in a stable order.
func (s *Service) walk(fn func(rel, part string, fi fs.FileInfo) error) error {
	return filepath.WalkDir(s.ConfigDir, func(p string, d fs.DirEntry, err error) error {
		if err != nil || d.IsDir() || !d.Type().IsRegular() {
			return nil // unreadable folders and special files are left out
		}
		rel, err := filepath.Rel(s.ConfigDir, p)
		if err != nil {
			return nil
		}
		rel = filepath.ToSlash(rel)
		part := PartOf(rel)
		if part == "" {
			return nil
		}
		fi, err := d.Info()
		if err != nil {
			return nil
		}
		return fn(rel, part, fi)
	})
}

// chosen is the essentials plus the known parts asked for, in order.
func chosen(parts []string) []string {
	out := []string{Essentials}
	for _, id := range PartIDs[1:] {
		if slices.Contains(parts, id) {
			out = append(out, id)
		}
	}
	return out
}

// NewLink returns a token for downloading an export of the chosen parts.
func (s *Service) NewLink(parts []string) (string, time.Time) {
	b := make([]byte, 24)
	rand.Read(b)
	token := hex.EncodeToString(b)
	expires := time.Now().Add(LinkTTL)
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.links == nil {
		s.links = map[string]link{}
	}
	for t, l := range s.links {
		if time.Now().After(l.expires) {
			delete(s.links, t)
		}
	}
	s.links[token] = link{parts: chosen(parts), expires: expires}
	return token, expires
}

// Link returns the parts a download token is for.
func (s *Service) Link(token string) ([]string, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	l, ok := s.links[token]
	if !ok || time.Now().After(l.expires) {
		return nil, false
	}
	return l.parts, true
}

// Export writes an export of parts as it's read: a consistent copy of the database is made
// first, then the zip is made while it's read. Closing the reader stops it.
func (s *Service) Export(ctx context.Context, parts []string) (io.ReadCloser, string, error) {
	parts = chosen(parts)
	snap := filepath.Join(s.ConfigDir, fmt.Sprintf(".export-%d.db", time.Now().UnixNano()))
	if err := db.Backup(ctx, s.DB, snap); err != nil {
		os.Remove(snap)
		return nil, "", err
	}
	schema, err := db.SchemaVersion(snap)
	if err != nil {
		os.Remove(snap)
		return nil, "", err
	}
	name := "marquee-export-" + time.Now().Format("20060102-1504") + ".zip"
	m := Manifest{Format: Format, Version: s.Version, Schema: schema, CreatedAt: time.Now().UTC(), Parts: parts}
	if s.ServerName != nil {
		m.ServerName = s.ServerName()
	}
	pr, pw := io.Pipe()
	go func() {
		defer os.Remove(snap)
		err := s.write(pw, m, snap)
		if err != nil && !errors.Is(err, io.ErrClosedPipe) {
			slog.Warn("export", "err", err)
		}
		pw.CloseWithError(err)
	}()
	return pr, name, nil
}

func (s *Service) write(w io.Writer, m Manifest, snap string) error {
	zw := zip.NewWriter(w)
	mw, err := zw.Create(manifestEntry)
	if err != nil {
		return err
	}
	if err := json.NewEncoder(mw).Encode(m); err != nil {
		return err
	}
	if err := addFile(zw, dbEntry, snap); err != nil {
		return err
	}
	if err := s.walk(func(rel, part string, fi fs.FileInfo) error {
		if !slices.Contains(m.Parts, part) {
			return nil
		}
		err := addFile(zw, filesDir+rel, filepath.Join(s.ConfigDir, filepath.FromSlash(rel)))
		if errors.Is(err, fs.ErrNotExist) {
			return nil // removed meanwhile (a cache file replaced)
		}
		return err
	}); err != nil {
		return err
	}
	return zw.Close()
}

// stored are file types already compressed: kept as they are, which is much quicker.
var stored = map[string]bool{".jpg": true, ".jpeg": true, ".png": true, ".webp": true, ".gif": true, ".zip": true,
	".gz": true, ".mp4": true, ".m4s": true, ".ts": true, ".mkv": true, ".avif": true}

func addFile(zw *zip.Writer, name, p string) error {
	f, err := os.Open(p)
	if err != nil {
		return err
	}
	defer f.Close()
	fi, err := f.Stat()
	if err != nil {
		return err
	}
	h := &zip.FileHeader{Name: name, Method: zip.Deflate, Modified: fi.ModTime()}
	if stored[strings.ToLower(path.Ext(name))] {
		h.Method = zip.Store
	}
	h.SetMode(0o644)
	w, err := zw.CreateHeader(h)
	if err != nil {
		return err
	}
	_, err = io.Copy(w, f)
	return err
}

// ---------- restore ----------

// Folder is a library folder of the export and whether this server can read it.
type Folder struct {
	Path  string
	Found bool
}

// Library is a library of the export.
type Library struct {
	Name    string
	Folders []Folder
}

// Preview describes the export waiting to be restored.
type Preview struct {
	File      string
	Size      int64
	Manifest  Manifest
	Users     int
	Libraries []Library
}

// waiting is the export to restore: an upload, or the newest marquee-export-*.zip copied
// into the config folder.
func (s *Service) waiting() (string, fs.FileInfo, error) {
	entries, err := os.ReadDir(s.ConfigDir)
	if err != nil {
		return "", nil, err
	}
	var best string
	var bestInfo fs.FileInfo
	for _, e := range entries {
		n := e.Name()
		if e.IsDir() || !strings.HasPrefix(n, "marquee-export") || !strings.HasSuffix(strings.ToLower(n), ".zip") {
			continue
		}
		fi, err := e.Info()
		if err != nil {
			continue
		}
		if bestInfo == nil || fi.ModTime().After(bestInfo.ModTime()) {
			best, bestInfo = n, fi
		}
	}
	if bestInfo == nil {
		return "", nil, ErrNoneWaiting
	}
	return filepath.Join(s.ConfigDir, best), bestInfo, nil
}

// Upload keeps an uploaded export in the config folder, replacing one uploaded before, and
// checks it.
func (s *Service) Upload(ctx context.Context, r io.Reader) (*Preview, error) {
	dest := filepath.Join(s.ConfigDir, uploadName)
	tmp := dest + ".tmp"
	f, err := os.Create(tmp)
	if err != nil {
		return nil, err
	}
	_, err = io.Copy(f, r)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		os.Remove(tmp)
		return nil, err
	}
	if err := os.Rename(tmp, dest); err != nil {
		return nil, err
	}
	// It's the newest file now, so the one checked.
	now := time.Now()
	os.Chtimes(dest, now, now)
	p, err := s.Check(ctx)
	if err != nil {
		os.Remove(dest)
	}
	return p, err
}

// Check checks the waiting export: it must be an export this version can restore. Its
// database is taken out (kept for the restore) and read for the preview.
func (s *Service) Check(ctx context.Context) (*Preview, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	file, fi, err := s.waiting()
	if err != nil {
		return nil, err
	}
	key := fmt.Sprintf("%s|%d|%d", file, fi.Size(), fi.ModTime().UnixNano())
	check := filepath.Join(s.ConfigDir, checkName)
	if s.checked != nil && s.key == key {
		if _, err := os.Stat(check); err == nil {
			return s.checked, nil
		}
	}
	s.checked = nil
	zr, err := zip.OpenReader(file)
	if err != nil {
		return nil, ErrNotExport
	}
	defer zr.Close()
	var m Manifest
	var dbFile *zip.File
	for _, f := range zr.File {
		switch f.Name {
		case manifestEntry:
			rc, err := f.Open()
			if err != nil {
				return nil, ErrNotExport
			}
			err = json.NewDecoder(rc).Decode(&m)
			rc.Close()
			if err != nil {
				return nil, ErrNotExport
			}
		case dbEntry:
			dbFile = f
		}
	}
	if m.Format == 0 || dbFile == nil {
		return nil, ErrNotExport
	}
	if m.Format > Format {
		return nil, ErrNewer
	}
	latest, err := db.LatestSchema()
	if err != nil {
		return nil, err
	}
	if m.Schema > latest {
		return nil, ErrNewer
	}
	if err := extract(dbFile, check); err != nil {
		return nil, err
	}
	p := &Preview{File: filepath.Base(file), Size: fi.Size(), Manifest: m}
	if err := readPreview(ctx, check, latest, p); err != nil {
		os.Remove(check)
		return nil, err
	}
	s.checked, s.key = p, key
	return p, nil
}

func readPreview(ctx context.Context, check string, latest int64, p *Preview) error {
	v, err := db.SchemaVersion(check)
	if err != nil {
		return ErrNotExport
	}
	if v > latest {
		return ErrNewer
	}
	d, err := sql.Open("sqlite", "file:"+check+"?mode=ro")
	if err != nil {
		return err
	}
	defer d.Close()
	if err := d.QueryRowContext(ctx, `SELECT COUNT(*) FROM users`).Scan(&p.Users); err != nil {
		return ErrNotExport
	}
	rows, err := d.QueryContext(ctx, `SELECT l.id, l.name, p.path FROM libraries l LEFT JOIN library_paths p ON p.library_id = l.id
		ORDER BY l.sort_order, l.id, p.path`)
	if err != nil {
		return ErrNotExport
	}
	defer rows.Close()
	last := int64(-1)
	for rows.Next() {
		var id int64
		var name string
		var folder sql.NullString
		if err := rows.Scan(&id, &name, &folder); err != nil {
			return err
		}
		if id != last {
			p.Libraries = append(p.Libraries, Library{Name: name, Folders: []Folder{}})
			last = id
		}
		if folder.Valid {
			fi, err := os.Stat(folder.String)
			l := &p.Libraries[len(p.Libraries)-1]
			l.Folders = append(l.Folders, Folder{Path: folder.String, Found: err == nil && fi.IsDir()})
		}
	}
	return rows.Err()
}

// Apply restores the waiting export: its files are written to the config folder, and its
// database waits for the next start (db.ApplyPendingRestore), which the caller then makes.
func (s *Service) Apply(ctx context.Context) error {
	p, err := s.Check(ctx)
	if err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	file := filepath.Join(s.ConfigDir, p.File)
	zr, err := zip.OpenReader(file)
	if err != nil {
		return ErrNotExport
	}
	names := make([]*zip.File, 0, len(zr.File))
	for _, f := range zr.File {
		rel, ok := strings.CutPrefix(f.Name, filesDir)
		if !ok || strings.HasSuffix(f.Name, "/") {
			continue
		}
		// Only the folders an export holds, inside the config folder.
		if !filepath.IsLocal(filepath.FromSlash(rel)) || PartOf(rel) == "" {
			continue
		}
		names = append(names, f)
	}
	sort.Slice(names, func(i, j int) bool { return names[i].Name < names[j].Name })
	for _, f := range names {
		if ctx.Err() != nil {
			zr.Close()
			return ctx.Err()
		}
		rel := strings.TrimPrefix(f.Name, filesDir)
		if err := extract(f, filepath.Join(s.ConfigDir, filepath.FromSlash(rel))); err != nil {
			zr.Close()
			return fmt.Errorf("restore %s: %w", rel, err)
		}
	}
	zr.Close()
	if err := os.Rename(filepath.Join(s.ConfigDir, checkName), db.PendingRestorePath(s.ConfigDir)); err != nil {
		return err
	}
	os.Remove(file)
	s.checked = nil
	slog.Info("restored export; restarting to use its database", "from", p.Manifest.ServerName, "version", p.Manifest.Version, "files", len(names))
	return nil
}

// Cancel removes the waiting exports and the database taken out of one.
func (s *Service) Cancel() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.checked = nil
	os.Remove(filepath.Join(s.ConfigDir, checkName))
	for {
		file, _, err := s.waiting()
		if errors.Is(err, ErrNoneWaiting) {
			return nil
		}
		if err != nil {
			return err
		}
		if err := os.Remove(file); err != nil {
			return err
		}
	}
}

// extract writes a zip entry to dest (through a temporary file).
func extract(f *zip.File, dest string) error {
	if err := os.MkdirAll(filepath.Dir(dest), 0o755); err != nil {
		return err
	}
	rc, err := f.Open()
	if err != nil {
		return err
	}
	defer rc.Close()
	tmp := dest + ".tmp"
	out, err := os.Create(tmp)
	if err != nil {
		return err
	}
	_, err = io.Copy(out, rc)
	if cerr := out.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		os.Remove(tmp)
		return err
	}
	if !f.Modified.IsZero() {
		os.Chtimes(tmp, f.Modified, f.Modified)
	}
	return os.Rename(tmp, dest)
}

// CleanUp removes database copies left by exports cut short by a restart.
func (s *Service) CleanUp() {
	matches, _ := filepath.Glob(filepath.Join(s.ConfigDir, ".export-*.db"))
	for _, m := range matches {
		os.Remove(m)
	}
}
