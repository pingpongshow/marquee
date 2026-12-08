package server

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"net"
	"net/http"
	"strings"

	"marquee/internal/i18n"
)

// errorText translates the message of API error responses ({"code", "message"}, status 400
// and up) into the request's language (USER-24). Fixed messages, declared once and marked
// with i18n.K, are translated here; messages with names or numbers in them are translated
// where they're made, with i18n.T. Other responses pass straight through.
type errorText struct {
	http.ResponseWriter
	ctx    context.Context
	status int
	buf    *bytes.Buffer // an error response's body, held until the handler is done
}

func (w *errorText) WriteHeader(status int) {
	if w.status != 0 {
		return
	}
	w.status = status
	if status >= 400 && strings.HasPrefix(w.Header().Get("Content-Type"), "application/json") && i18n.Lang(w.ctx) != "en" {
		w.buf = &bytes.Buffer{}
		return
	}
	w.ResponseWriter.WriteHeader(status)
}

func (w *errorText) Write(b []byte) (int, error) {
	if w.status == 0 {
		w.WriteHeader(http.StatusOK)
	}
	if w.buf != nil {
		return w.buf.Write(b)
	}
	return w.ResponseWriter.Write(b)
}

// finish writes a held error response, its message translated.
func (w *errorText) finish() {
	if w.buf == nil {
		return
	}
	body := w.buf.Bytes()
	var e map[string]any
	if json.Unmarshal(body, &e) == nil {
		if msg, ok := e["message"].(string); ok && msg != "" {
			if tr := i18n.T(w.ctx, msg); tr != msg {
				e["message"] = tr
				if b, err := json.Marshal(e); err == nil {
					body = append(b, '\n')
				}
			}
		}
	}
	w.Header().Del("Content-Length")
	w.ResponseWriter.WriteHeader(w.status)
	_, _ = w.ResponseWriter.Write(body)
}

func (w *errorText) Flush() {
	if w.buf != nil {
		return
	}
	if f, ok := w.ResponseWriter.(http.Flusher); ok {
		f.Flush()
	}
}

func (w *errorText) Hijack() (net.Conn, *bufio.ReadWriter, error) {
	return http.NewResponseController(w.ResponseWriter).Hijack()
}

func (w *errorText) Unwrap() http.ResponseWriter { return w.ResponseWriter }
