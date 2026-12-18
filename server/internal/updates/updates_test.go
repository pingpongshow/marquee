package updates

import (
	"context"
	"database/sql"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"

	"marquee/internal/db"
	"marquee/internal/notify"
	"marquee/internal/settings"
)

func TestNewer(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want bool
	}{
		{"1.17.4", "1.17.3", true},
		{"1.17.10", "1.17.9", true},
		{"v2.0.0", "1.99.99", true},
		{"1.17.3", "1.17.3", false},
		{"1.17.2", "1.17.3", false},
		{"1.17.4", "dev", false},
		{"", "1.17.3", false},
	} {
		if got := Newer(c.a, c.b); got != c.want {
			t.Errorf("Newer(%q, %q) = %v", c.a, c.b, got)
		}
	}
}

type env struct {
	db      *sql.DB
	store   *settings.Store
	alerts  *notify.Alerts
	tag     atomic.Value
	checker *Checker
}

func newEnv(t *testing.T, current string) *env {
	dir := t.TempDir()
	d, err := db.Open(context.Background(), filepath.Join(dir, "t.db"), filepath.Join(dir, "b"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { d.Close() })
	store, err := settings.Open(context.Background(), d)
	if err != nil {
		t.Fatal(err)
	}
	e := &env{db: d, store: store, alerts: &notify.Alerts{DB: d, Settings: store, Mail: &notify.Mailer{Settings: store}, Sync: true}}
	e.tag.Store("v1.17.3")
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/repos/"+Repo+"/releases/latest" {
			http.NotFound(w, r)
			return
		}
		tag := e.tag.Load().(string)
		if tag == "" {
			http.Error(w, "rate limited", http.StatusForbidden)
			return
		}
		w.Write([]byte(`{"tag_name":"` + tag + `","html_url":"https://github.com/` + Repo + `/releases/tag/` + tag + `"}`))
	}))
	t.Cleanup(srv.Close)
	e.checker = &Checker{DB: d, Settings: store, Alerts: e.alerts, Current: current, API: srv.URL}
	return e
}

func (e *env) updateNotifications(t *testing.T) []notify.Notification {
	t.Helper()
	list, _, err := e.alerts.List(context.Background(), 50)
	if err != nil {
		t.Fatal(err)
	}
	var out []notify.Notification
	for _, n := range list {
		if n.Type == settings.AlertUpdateAvailable {
			out = append(out, n)
		}
	}
	return out
}

// A newer release is announced once, stays (listed first) until it's dismissed, isn't
// announced again after that, and a later release replaces an earlier one's notice.
func TestCheckAnnouncesOnce(t *testing.T) {
	ctx := context.Background()
	e := newEnv(t, "1.17.3")
	s, err := e.checker.Check(ctx)
	if err != nil || s.Available || s.Latest != "1.17.3" {
		t.Fatalf("up to date: %+v %v", s, err)
	}
	if n := e.updateNotifications(t); len(n) != 0 {
		t.Fatalf("announced while up to date: %+v", n)
	}

	e.tag.Store("v1.17.4")
	if s, _ = e.checker.Check(ctx); !s.Available || s.Latest != "1.17.4" || !strings.HasSuffix(s.URL, "/v1.17.4") {
		t.Fatalf("newer: %+v", s)
	}
	n := e.updateNotifications(t)
	if len(n) != 1 || !strings.Contains(n[0].Title, "1.17.4") || !strings.Contains(n[0].Message, "1.17.3") {
		t.Fatalf("notice: %+v", n)
	}
	// Other alerts come after it; it's still first.
	e.alerts.Raise(ctx, notify.Alert{Type: settings.AlertTaskFailed, Subject: "x", Title: "Task failed"})
	if list, _, _ := e.alerts.List(ctx, 50); list[0].Type != settings.AlertUpdateAvailable {
		t.Errorf("first in the bell: %s", list[0].Type)
	}
	// Old notifications are pruned; this one isn't.
	e.db.Exec(`UPDATE notifications SET created_at = '2000-01-01T00:00:00.000Z'`)
	e.alerts.Prune(ctx)
	if len(e.updateNotifications(t)) != 1 {
		t.Fatal("the update notice was pruned")
	}

	// Checked again (the next day, after a restart): not announced twice.
	e.checker.Check(ctx)
	if len(e.updateNotifications(t)) != 1 {
		t.Fatal("announced twice")
	}
	if err := e.alerts.Dismiss(ctx, n[0].ID); err != nil {
		t.Fatal(err)
	}
	(&Checker{DB: e.db, Settings: e.store, Alerts: e.alerts, Current: "1.17.3", API: e.checker.API}).Check(ctx)
	if len(e.updateNotifications(t)) != 0 {
		t.Fatal("announced again after it was closed")
	}

	// A later release replaces the earlier notice.
	e.tag.Store("v1.17.5")
	e.checker.Check(ctx)
	e.tag.Store("v1.18.0")
	e.checker.Check(ctx)
	if n := e.updateNotifications(t); len(n) != 1 || !strings.Contains(n[0].Title, "1.18.0") {
		t.Fatalf("notices: %+v", n)
	}
}

// A failed check keeps the last release found; the status survives a restart.
func TestStatusKeptAcrossFailuresAndRestarts(t *testing.T) {
	ctx := context.Background()
	e := newEnv(t, "1.17.3")
	e.tag.Store("v1.17.4")
	e.checker.Check(ctx)
	e.tag.Store("")
	s, err := e.checker.Check(ctx)
	if err == nil || s.Err == "" || s.Latest != "1.17.4" || !s.Available {
		t.Fatalf("failed check: %+v %v", s, err)
	}
	restarted := &Checker{DB: e.db, Settings: e.store, Current: "1.17.4"}
	if s := restarted.Status(); s.Latest != "1.17.4" || s.Available || s.CheckedAt.IsZero() {
		t.Fatalf("after updating and restarting: %+v", s)
	}
}

// With checks turned off the daily task doesn't ask GitHub.
func TestTaskOff(t *testing.T) {
	ctx := context.Background()
	e := newEnv(t, "1.17.3")
	e.store.Update(ctx, func(s *settings.Settings) error { s.General.CheckForUpdates = false; return nil })
	e.tag.Store("v9.0.0")
	if msg, err := e.checker.Task()(ctx); err != nil || msg != "Update checks are off" {
		t.Fatalf("%q %v", msg, err)
	}
	if s := e.checker.Status(); !s.CheckedAt.IsZero() {
		t.Fatalf("GitHub was asked: %+v", s)
	}
}
