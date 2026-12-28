package server

import (
	"bytes"
	"context"
	"log/slog"
	"net/http/httptest"
	"strings"
	"testing"
)

// A request whose client went away isn't an error in the log; a real failure still is.
func TestCanceledRequestLog(t *testing.T) {
	h := newHarness(t)
	var log bytes.Buffer
	old := slog.Default()
	slog.SetDefault(slog.New(slog.NewTextHandler(&log, nil)))
	defer slog.SetDefault(old)

	get := func(ctx context.Context) int {
		log.Reset()
		w := httptest.NewRecorder()
		h.srv.Config.Handler.ServeHTTP(w, httptest.NewRequest("GET", "/api/v1/system/info", nil).WithContext(ctx))
		return w.Code
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if code := get(ctx); code != statusClientClosed || log.Len() != 0 {
		t.Errorf("canceled: %d, log %q", code, log.String())
	}
	h.db.Close()
	if code := get(context.Background()); code != 500 || strings.Count(log.String(), "level=ERROR") != 2 {
		t.Errorf("failed: %d, log %q", code, log.String())
	}
}
