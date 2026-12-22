package settings

import (
	"context"
	"encoding/json"
	"slices"
	"testing"
)

// New servers try VA-API after Quick Sync, before the CPU.
func TestDefaultEncoderOrder(t *testing.T) {
	s, err := Open(context.Background(), openDB(t))
	if err != nil {
		t.Fatal(err)
	}
	if tc := s.Get().Transcoder; !slices.Equal(tc.EncoderOrder, []string{"nvenc", "qsv", "vaapi", "software"}) || tc.EncodersVersion != EncodersVersion {
		t.Errorf("new server encoders: %v (version %d)", tc.EncoderOrder, tc.EncodersVersion)
	}
}

// Existing servers get VA-API once, before the CPU; an admin who takes it out keeps it out.
func TestEncodersUpgradeOnce(t *testing.T) {
	ctx := context.Background()
	d := openDB(t)
	old := map[string]any{"transcoder": map[string]any{"encoderOrder": []string{"qsv", "nvenc", "software"}, "maxConcurrentTranscodes": 4,
		"preset": "balanced", "throttleSegmentsAhead": 30}}
	raw, _ := json.Marshal(old)
	if _, err := d.Exec(`INSERT INTO settings(key, value) VALUES (?, ?)`, keyServer, string(raw)); err != nil {
		t.Fatal(err)
	}
	s, err := Open(ctx, d)
	if err != nil {
		t.Fatal(err)
	}
	if tc := s.Get().Transcoder; !slices.Equal(tc.EncoderOrder, []string{"qsv", "nvenc", "vaapi", "software"}) || tc.EncodersVersion != EncodersVersion {
		t.Fatalf("upgraded: %v (version %d)", tc.EncoderOrder, tc.EncodersVersion)
	}
	var stored string
	d.QueryRow(`SELECT value FROM settings WHERE key = ?`, keyServer).Scan(&stored)
	var back Settings
	json.Unmarshal([]byte(stored), &back)
	if back.Transcoder.EncodersVersion != EncodersVersion || !slices.Contains(back.Transcoder.EncoderOrder, "vaapi") {
		t.Errorf("not persisted: %s", stored)
	}
	if _, err := s.Update(ctx, func(st *Settings) error {
		st.Transcoder.EncoderOrder = []string{"nvenc", "software"}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	s2, err := Open(ctx, d)
	if err != nil {
		t.Fatal(err)
	}
	if o := s2.Get().Transcoder.EncoderOrder; !slices.Equal(o, []string{"nvenc", "software"}) {
		t.Errorf("re-added after opt-out: %v", o)
	}

	// An order without the CPU gets VA-API at the end.
	tc := Transcoder{EncoderOrder: []string{"nvenc"}}
	if !upgradeEncoders(&tc) || !slices.Equal(tc.EncoderOrder, []string{"nvenc", "vaapi"}) {
		t.Errorf("no software: %v", tc.EncoderOrder)
	}
}
