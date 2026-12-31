package playback

import (
	"encoding/binary"
	"testing"
)

func mkbox(typ string, body ...[]byte) []byte {
	n := 8
	for _, b := range body {
		n += len(b)
	}
	out := binary.BigEndian.AppendUint32(nil, uint32(n))
	out = append(out, typ...)
	for _, b := range body {
		out = append(out, b...)
	}
	return out
}

// A copied stream starting before zero (The Fountain: B-frames and an edit list) has a
// negative first decode time, written wrapped. It belongs to segment 0, not the last one.
func TestNegativeFragmentTimeIsSegmentZero(t *testing.T) {
	tfhd := mkbox("tfhd", []byte{0, 0, 0, 0}, binary.BigEndian.AppendUint32(nil, 1))
	neg := int64(-100_000) // -0.083 s at 1.2 MHz
	tfdt := mkbox("tfdt", []byte{1, 0, 0, 0}, binary.BigEndian.AppendUint64(nil, uint64(neg)))
	moof := mkbox("moof", mkbox("traf", tfhd, tfdt))
	got, ok := fragmentTime(moof, 1, 1_200_000)
	if !ok || got > -0.08 || got < -0.09 {
		t.Fatalf("time %v %v", got, ok)
	}
	if k := segmentFor([]float64{0, 13.68, 22.94, 33.28}, got); k != 0 {
		t.Fatalf("segment %d", k)
	}
}

// Android's player refuses a negative audio decode time (AAC priming in an MP4): it is
// written as zero; the video track and positive times are left alone.
func TestClampNegativeDecodeTimes(t *testing.T) {
	traf := func(id uint32, dt int64) []byte {
		return mkbox("traf", mkbox("tfhd", []byte{0, 0, 0, 0}, binary.BigEndian.AppendUint32(nil, id)),
			mkbox("tfdt", []byte{1, 0, 0, 0}, binary.BigEndian.AppendUint64(nil, uint64(dt))))
	}
	moof := mkbox("moof", traf(1, -9_000), traf(2, -1014), traf(3, 4_800))
	clampNegativeDecodeTimes(moof, 1)
	if v, _ := fragmentTime(moof, 1, 90_000); v != -0.1 {
		t.Fatalf("video %v", v)
	}
	if a, _ := fragmentTime(moof, 2, 48_000); a != 0 {
		t.Fatalf("audio %v", a)
	}
	if o, _ := fragmentTime(moof, 3, 48_000); o != 0.1 {
		t.Fatalf("other %v", o)
	}
}

// The Designer's keyframe at 5:25.617 is decoded 0.417 s before it's shown: it belongs to the
// segment planned at its shown time, not to the one before.
func TestShownTimePlacesEarlyDecodedKeyframe(t *testing.T) {
	be := binary.BigEndian
	tfhd := mkbox("tfhd", []byte{0, 0, 0, 0}, be.AppendUint32(nil, 1))
	tfdt := mkbox("tfdt", []byte{1, 0, 0, 0}, be.AppendUint64(nil, 325_200))
	trun := func(flags uint32, fields ...int32) []byte {
		b := be.AppendUint32(be.AppendUint32(nil, 1<<24|flags), 1)
		for _, f := range fields {
			b = be.AppendUint32(b, uint32(f))
		}
		return mkbox("trun", b)
	}
	plan := []float64{304.763, 315.19, 325.617, 332.332}
	for name, c := range map[string]struct {
		trun []byte
		want float64
	}{
		"every field":     {trun(0xF05, 1, 2, 3, 4, 5, 417), 325.617},
		"offset only":     {trun(0x800, 417), 325.617},
		"negative offset": {trun(0x800, -100), 325.1},
		"no offsets":      {trun(0x200, 9), 325.2},
		"cut short":       {trun(0xF05, 1, 2), 325.2},
		"no trun":         {nil, 325.2},
	} {
		moof := mkbox("moof", mkbox("traf", tfhd, tfdt, c.trun))
		got, ok := shownTime(moof, 1, 1000)
		if !ok || got < c.want-0.0005 || got > c.want+0.0005 {
			t.Errorf("%s: %v %v, want %v", name, got, ok, c.want)
		}
		if k := segmentFor(plan, got); c.want == 325.617 && k != 2 {
			t.Errorf("%s: segment %d", name, k)
		}
	}
	if _, ok := shownTime(mkbox("moof", mkbox("traf", tfhd, tfdt)), 2, 1000); ok {
		t.Error("found a track that isn't there")
	}
}
