package playback

import (
	"bytes"
	"encoding/binary"
	"testing"
)

func nalWithType(t int, payload ...byte) []byte {
	return append([]byte{byte(t << 1), 1}, payload...)
}

func testHVCC(sets ...[]byte) []byte {
	h := make([]byte, 22)
	h[0] = 1
	h[21] = 0xf3 // lengthSizeMinusOne = 3
	var arrays []byte
	for _, n := range sets {
		arrays = append(arrays, 0x80|byte(hevcNALType(n)), 0, 1, byte(len(n)>>8), byte(len(n)))
		arrays = append(arrays, n...)
	}
	return append(append(h, byte(len(sets))), arrays...)
}

func lengthPrefixed(nals ...[]byte) []byte {
	var b []byte
	for _, n := range nals {
		b = binary.BigEndian.AppendUint32(b, uint32(len(n)))
		b = append(b, n...)
	}
	return b
}

// testFragment builds an init header (ftyp + moov with one HEVC track 1) and a fragment
// (moof + mdat) whose only sample is sample.
func testFragment(hvcc, sample []byte) (header, moof, mdat []byte) {
	entry := makeBox("hvc1", append(make([]byte, 78), makeBox("hvcC", hvcc)...))
	stsd := makeBox("stsd", append([]byte{0, 0, 0, 0, 0, 0, 0, 1}, entry...))
	trak := makeBox("trak", makeBox("mdia", makeBox("minf", makeBox("stbl", stsd))))
	header = append(makeBox("ftyp", []byte("isom\x00\x00\x02\x00")), makeBox("moov", trak)...)

	tfhd := makeBox("tfhd", []byte{0, 0x02, 0, 0, 0, 0, 0, 1}) // default-base-is-moof, track 1
	trunBody := []byte{0, 0, 0x02, 0x01, 0, 0, 0, 1}           // data offset, sample sizes; 1 sample
	trunBody = binary.BigEndian.AppendUint32(trunBody, 0)      // data offset, set below
	trunBody = binary.BigEndian.AppendUint32(trunBody, uint32(len(sample)))
	moof = makeBox("moof", makeBox("traf", append(tfhd, makeBox("trun", trunBody)...)))
	off := len(moof) + 8
	binary.BigEndian.PutUint32(moof[len(moof)-8:], uint32(off))
	return header, moof, makeBox("mdat", sample)
}

func TestFixHVCCReplacesStaleParameterSets(t *testing.T) {
	vps, spsOld, ppsOld := nalWithType(hevcVPS, 1), nalWithType(hevcSPS, 1, 0x01, 0x60, 0, 0, 0, 0x90, 0, 0, 0, 0, 0, 0x5d), nalWithType(hevcPPS, 1)
	spsNew := nalWithType(hevcSPS, 1, 0x01, 0x60, 0, 0, 0, 0x90, 0, 0, 0, 0, 0, 0x78, 0xaa)
	ppsNew := nalWithType(hevcPPS, 2)
	sample := lengthPrefixed(nalWithType(35, 0x50), vps, spsNew, ppsNew, nalWithType(19, 0xaf, 0xbe))
	header, moof, mdat := testFragment(testHVCC(vps, spsOld, ppsOld), sample)

	fixed := fixHVCC(header, moof, mdat, 1)
	if bytes.Equal(fixed, header) {
		t.Fatal("hvcC was not rewritten")
	}
	moov := fixed[bytes.Index(fixed, []byte("moov"))-4:]
	stsd := find(moov[8:], "trak", "mdia", "minf", "stbl", "stsd")
	hvcc := find(stsd[8+8+78:], "hvcC") // past stsd's entry count, the entry's header and fields
	if hvcc == nil {
		t.Fatal("no hvcC in the rewritten moov")
	}
	arrays, ok := hvccArrays(hvcc)
	if !ok || len(arrays) != 3 {
		t.Fatalf("arrays = %v, %v", arrays, ok)
	}
	if !bytes.Equal(arrays[1].nals[0], spsNew) || !bytes.Equal(arrays[2].nals[0], ppsNew) || !bytes.Equal(arrays[0].nals[0], vps) {
		t.Fatalf("parameter sets not replaced: %x", hvcc)
	}
	if hvcc[12] != 0x78 {
		t.Errorf("level = %#x, want the new SPS's 0x78", hvcc[12])
	}
	if got := int(binary.BigEndian.Uint32(moov[:4])); got != len(moov) {
		t.Errorf("moov size %d, want %d", got, len(moov))
	}
}

func TestFixHVCCLeavesMatchingHeader(t *testing.T) {
	vps, sps, pps := nalWithType(hevcVPS, 1), nalWithType(hevcSPS, 1, 2, 3), nalWithType(hevcPPS, 1)
	sample := lengthPrefixed(vps, sps, pps, nalWithType(19, 0xaf))
	header, moof, mdat := testFragment(testHVCC(vps, sps, pps), sample)
	if got := fixHVCC(header, moof, mdat, 1); !bytes.Equal(got, header) {
		t.Error("a matching hvcC was rewritten")
	}
	// No parameter sets in the frame: keep the header's.
	header, moof, mdat = testFragment(testHVCC(vps, sps, pps), lengthPrefixed(nalWithType(19, 0xaf)))
	if got := fixHVCC(header, moof, mdat, 1); !bytes.Equal(got, header) {
		t.Error("hvcC rewritten without parameter sets in the frame")
	}
}

func TestUnescapeRBSP(t *testing.T) {
	if got := unescapeRBSP([]byte{1, 0, 0, 3, 1, 0, 0, 3}); !bytes.Equal(got, []byte{1, 0, 0, 1, 0, 0}) {
		t.Errorf("got %x", got)
	}
}
