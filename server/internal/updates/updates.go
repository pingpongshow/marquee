// Package updates tells administrators when a newer Marquee release is out (ADM-5). It asks
// GitHub for the latest release once a day; installing it stays with the administrator, who
// updates the container the way they installed it.
package updates

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"marquee/internal/i18n"
	"marquee/internal/notify"
	"marquee/internal/settings"
)

// TaskID is the scheduled task that checks.
const TaskID = "check-updates"

// Repo is the GitHub repository Marquee is released from.
const Repo = "pingpongshow/marquee"

// announcedKey (in the settings table) is the release last announced, so a restart or the
// next day's check doesn't announce it again after an administrator has closed it.
const announcedKey = "update_announced"

// latestKey (in the settings table) keeps the last successful check across restarts.
const latestKey = "update_latest"

// Status is the running version and the latest release.
type Status struct {
	Current   string
	Latest    string // empty until a check succeeds
	URL       string // the latest release's page
	Available bool   // Latest is newer than Current
	CheckedAt time.Time
	Err       string // why the last check failed (since the server started)
}

// Checker asks GitHub for the latest release and raises an alert for a newer one.
type Checker struct {
	DB       *sql.DB
	Settings *settings.Store
	Alerts   *notify.Alerts
	Current  string // the running version (config.Version)
	// API is GitHub's API address (tests); empty is https://api.github.com.
	API  string
	HTTP *http.Client

	mu     sync.Mutex
	status Status
	loaded bool
	run    sync.Mutex // one check at a time
}

// saved is the last successful check, as kept in the settings table.
type saved struct {
	Latest    string    `json:"latest"`
	URL       string    `json:"url"`
	CheckedAt time.Time `json:"checkedAt"`
}

// Status returns what the last check found (before a restart too).
func (c *Checker) Status() Status {
	c.mu.Lock()
	defer c.mu.Unlock()
	if !c.loaded && c.DB != nil {
		c.loaded = true
		var raw string
		var v saved
		if c.DB.QueryRow(`SELECT value FROM settings WHERE key = ?`, latestKey).Scan(&raw) == nil && json.Unmarshal([]byte(raw), &v) == nil && c.status.CheckedAt.IsZero() {
			c.status = Status{Latest: v.Latest, URL: v.URL, CheckedAt: v.CheckedAt}
		}
	}
	s := c.status
	s.Current = c.Current
	s.Available = Newer(s.Latest, c.Current)
	return s
}

// Task is the daily check. It does nothing while checks are turned off.
func (c *Checker) Task() func(ctx context.Context) (string, error) {
	return func(ctx context.Context) (string, error) {
		if !c.Settings.Get().General.CheckForUpdates {
			return i18n.K("Update checks are off"), nil
		}
		s, err := c.Check(ctx)
		switch {
		case err != nil:
			return "", err
		case s.Available:
			return i18n.K("A newer Marquee release is available"), nil
		}
		return i18n.K("Marquee is up to date"), nil
	}
}

// Check asks GitHub for the latest release now, and announces it to the administrators if
// it's newer than the running version and hasn't been announced before.
func (c *Checker) Check(ctx context.Context) (Status, error) {
	c.run.Lock()
	defer c.run.Unlock()
	tag, url, err := c.latest(ctx)
	c.Status() // the saved check, for a failed one to keep showing
	c.mu.Lock()
	c.status.CheckedAt = time.Now()
	if err != nil {
		c.status.Err = err.Error()
	} else {
		c.status.Err = ""
		c.status.Latest, c.status.URL = strings.TrimPrefix(tag, "v"), url
	}
	s := c.status
	s.Current = c.Current
	s.Available = Newer(s.Latest, c.Current)
	c.mu.Unlock()
	if err != nil {
		return s, err
	}
	if raw, err := json.Marshal(saved{Latest: s.Latest, URL: s.URL, CheckedAt: s.CheckedAt}); err == nil {
		c.setKey(ctx, latestKey, string(raw))
	}
	if s.Available && c.announced(ctx) != s.Latest {
		c.Alerts.Raise(ctx, notify.Alert{Type: settings.AlertUpdateAvailable, Subject: s.Latest,
			Title:   i18n.K("Marquee {latest} is available"),
			Message: i18n.K("This server runs Marquee {current}. Update the container the way you installed it (Unraid, Docker Compose, …); your settings and library are kept. What's new: {url}"),
			Args:    []any{"latest", s.Latest, "current", s.Current, "url", s.URL}})
		c.setKey(ctx, announcedKey, s.Latest)
	}
	return s, nil
}

func (c *Checker) setKey(ctx context.Context, key, value string) {
	c.DB.ExecContext(ctx, `INSERT INTO settings(key, value) VALUES (?, ?)
		ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')`, key, value)
}

func (c *Checker) announced(ctx context.Context) string {
	var v string
	c.DB.QueryRowContext(ctx, `SELECT value FROM settings WHERE key = ?`, announcedKey).Scan(&v)
	return v
}

// latest returns the latest release's tag and page.
func (c *Checker) latest(ctx context.Context) (tag, url string, err error) {
	api := c.API
	if api == "" {
		api = "https://api.github.com"
	}
	client := c.HTTP
	if client == nil {
		client = &http.Client{Timeout: 30 * time.Second}
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, api+"/repos/"+Repo+"/releases/latest", nil)
	if err != nil {
		return "", "", err
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("User-Agent", "Marquee/"+c.Current)
	resp, err := client.Do(req)
	if err != nil {
		return "", "", fmt.Errorf("GitHub can't be reached: %w", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return "", "", fmt.Errorf("GitHub answered %s", resp.Status)
	}
	var out struct {
		TagName string `json:"tag_name"`
		HTMLURL string `json:"html_url"`
	}
	if err := json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&out); err != nil {
		return "", "", fmt.Errorf("GitHub's answer can't be read: %w", err)
	}
	if _, ok := parse(out.TagName); !ok {
		return "", "", errors.New("GitHub's latest release has no version number: " + out.TagName)
	}
	return out.TagName, out.HTMLURL, nil
}

// Newer reports whether version a is newer than b ("1.17.10" > "1.17.9"). A version that
// isn't a release number (a development build) is never newer or older.
func Newer(a, b string) bool {
	x, ok1 := parse(a)
	y, ok2 := parse(b)
	if !ok1 || !ok2 {
		return false
	}
	for i := range x {
		if x[i] != y[i] {
			return x[i] > y[i]
		}
	}
	return false
}

// parse reads "1.2.3" or "v1.2.3".
func parse(v string) ([3]int, bool) {
	var out [3]int
	parts := strings.Split(strings.TrimPrefix(strings.TrimSpace(v), "v"), ".")
	if len(parts) != 3 {
		return out, false
	}
	for i, p := range parts {
		n, err := strconv.Atoi(p)
		if err != nil || n < 0 {
			return out, false
		}
		out[i] = n
	}
	return out, true
}
