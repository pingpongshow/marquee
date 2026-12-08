package playback

import (
	"bytes"
	"encoding/binary"
)

// HEVC configuration repair for copied video.
//
// Apple players decode hvc1 video with the parameter sets (VPS, SPS, PPS) of the init
// segment's hvcC box alone, and ignore any carried in the frames. Some files carry a codec
// header that doesn't describe their video: a stream re-encoded or spliced after the header
// was written keeps the old one, while its keyframes hold the real parameter sets. FFmpeg
// copies the stale header into hvcC, so an Apple TV played the sound with no picture.
// fixHVCC rewrites hvcC from the parameter sets of the first keyframe when they differ.

// hevcNALType returns the type of an HEVC NAL unit.
func hevcNALType(nal []byte) int {
	if len(nal) < 2 {
		return -1
	}
	return int(nal[0]>>1) & 0x3f
}

const (
	hevcVPS = 32
	hevcSPS = 33
	hevcPPS = 34
)

// hevcParamSets returns the distinct VPS, SPS and PPS NAL units of a length-prefixed sample,
// in the order they first appear, keyed by NAL type.
func hevcParamSets(sample []byte, lengthSize int) map[int][][]byte {
	sets := map[int][][]byte{}
	for len(sample) >= lengthSize {
		n := 0
		for i := 0; i < lengthSize; i++ {
			n = n<<8 | int(sample[i])
		}
		sample = sample[lengthSize:]
		if n <= 0 || n > len(sample) {
			break
		}
		nal := sample[:n]
		sample = sample[n:]
		if t := hevcNALType(nal); t == hevcVPS || t == hevcSPS || t == hevcPPS {
			dup := false
			for _, s := range sets[t] {
				if bytes.Equal(s, nal) {
					dup = true
					break
				}
			}
			if !dup {
				sets[t] = append(sets[t], append([]byte(nil), nal...))
			}
		}
	}
	return sets
}

// hvccArrays parses the NAL arrays of an hvcC body. ok is false when it is malformed.
func hvccArrays(hvcc []byte) (arrays []hvccArray, ok bool) {
	if len(hvcc) < 23 {
		return nil, false
	}
	p := hvcc[23:]
	for i := 0; i < int(hvcc[22]); i++ {
		if len(p) < 3 {
			return nil, false
		}
		a := hvccArray{head: p[0], typ: int(p[0] & 0x3f)}
		count := int(binary.BigEndian.Uint16(p[1:3]))
		p = p[3:]
		for j := 0; j < count; j++ {
			if len(p) < 2 {
				return nil, false
			}
			n := int(binary.BigEndian.Uint16(p[:2]))
			if len(p) < 2+n {
				return nil, false
			}
			a.nals = append(a.nals, p[2:2+n])
			p = p[2+n:]
		}
		arrays = append(arrays, a)
	}
	return arrays, true
}

type hvccArray struct {
	head byte // array_completeness, reserved, NAL_unit_type
	typ  int
	nals [][]byte
}

// rebuildHVCC returns hvcc with its VPS, SPS and PPS replaced by sets, or nil when they
// already match (or the sample carries none, or hvcc can't be read).
func rebuildHVCC(hvcc []byte, sets map[int][][]byte) []byte {
	if len(sets[hevcSPS]) == 0 || len(sets[hevcPPS]) == 0 {
		return nil
	}
	arrays, ok := hvccArrays(hvcc)
	if !ok {
		return nil
	}
	have := map[int][][]byte{}
	for _, a := range arrays {
		have[a.typ] = append(have[a.typ], a.nals...)
	}
	same := true
	for _, t := range []int{hevcVPS, hevcSPS, hevcPPS} {
		if len(sets[t]) == 0 {
			continue // e.g. no VPS in the frame: keep the header's
		}
		if len(have[t]) != len(sets[t]) {
			same = false
			break
		}
		for i := range sets[t] {
			if !bytes.Equal(have[t][i], sets[t][i]) {
				same = false
			}
		}
	}
	if same {
		return nil
	}

	out := append([]byte(nil), hvcc[:22]...)
	// The general profile, tier and level follow the SPS's first byte (after the two-byte NAL
	// header); they fill hvcC bytes 1–12.
	if rbsp := unescapeRBSP(sets[hevcSPS][0]); len(rbsp) >= 15 {
		copy(out[1:13], rbsp[3:15])
	}
	var body []byte
	count := 0
	add := func(head byte, nals [][]byte) {
		body = append(body, head, byte(len(nals)>>8), byte(len(nals)))
		for _, n := range nals {
			body = append(body, byte(len(n)>>8), byte(len(n)))
			body = append(body, n...)
		}
		count++
	}
	for _, t := range []int{hevcVPS, hevcSPS, hevcPPS} {
		nals := sets[t]
		if len(nals) == 0 {
			nals = have[t]
		}
		if len(nals) > 0 {
			add(0x80|byte(t), nals) // complete: every set is in hvcC, as hvc1 requires
		}
	}
	for _, a := range arrays { // SEI and anything else stay as they were
		if a.typ != hevcVPS && a.typ != hevcSPS && a.typ != hevcPPS {
			add(a.head, a.nals)
		}
	}
	out = append(out, byte(count))
	return append(out, body...)
}

// unescapeRBSP removes emulation prevention bytes (00 00 03 → 00 00).
func unescapeRBSP(nal []byte) []byte {
	out := make([]byte, 0, len(nal))
	zeros := 0
	for _, c := range nal {
		if zeros >= 2 && c == 3 {
			zeros = 0
			continue
		}
		if c == 0 {
			zeros++
		} else {
			zeros = 0
		}
		out = append(out, c)
	}
	return out
}

// childOffset is where a box's child boxes start in its body.
func childOffset(typ string) int {
	switch typ {
	case "stsd":
		return 8 // version, flags, entry count
	case "hvc1", "hev1":
		return 78 // visual sample entry fields
	}
	return 0
}

// rewriteBox returns the box b (header included) with the first descendant along path
// replaced by fn(body). An element "hvc1|hev1" matches either type. ok is false when there
// is no such descendant or fn declines (returns nil).
func rewriteBox(b []byte, path []string, fn func(body []byte) []byte) ([]byte, bool) {
	if len(b) < 8 || binary.BigEndian.Uint32(b[:4]) == 1 {
		return nil, false // 64-bit sizes don't occur in an init segment
	}
	typ := string(b[4:8])
	body := b[8:]
	if len(path) == 0 {
		nb := fn(body)
		if nb == nil {
			return nil, false
		}
		return makeBox(typ, nb), true
	}
	skip := childOffset(typ)
	if len(body) < skip {
		return nil, false
	}
	want := path[0]
	p := skip
	for p+8 <= len(body) {
		size := int(binary.BigEndian.Uint32(body[p : p+4]))
		if size < 8 || p+size > len(body) {
			return nil, false
		}
		ct := string(body[p+4 : p+8])
		if ct == want || (want == "hvc1|hev1" && (ct == "hvc1" || ct == "hev1")) {
			if nc, ok := rewriteBox(body[p:p+size], path[1:], fn); ok {
				nb := make([]byte, 0, len(body)-size+len(nc))
				nb = append(nb, body[:p]...)
				nb = append(nb, nc...)
				nb = append(nb, body[p+size:]...)
				return makeBox(typ, nb), true
			}
		}
		p += size
	}
	return nil, false
}

func makeBox(typ string, body []byte) []byte {
	b := make([]byte, 8, 8+len(body))
	binary.BigEndian.PutUint32(b[:4], uint32(8+len(body)))
	copy(b[4:8], typ)
	return append(b, body...)
}

// firstSample returns the first sample of track id in a fragment (moof followed by mdat,
// both with their headers), or nil if it can't be located.
func firstSample(moof, mdat []byte, id uint32) []byte {
	var sample []byte
	children(moof[8:], func(typ string, traf []byte) bool {
		if typ != "traf" {
			return true
		}
		tfhd := find(traf, "tfhd")
		if len(tfhd) < 8 || binary.BigEndian.Uint32(tfhd[4:8]) != id {
			return true
		}
		flags := binary.BigEndian.Uint32(tfhd[0:4]) & 0xffffff
		if flags&0x01 != 0 {
			return false // explicit base data offset: not what FFmpeg writes here
		}
		p := 8
		for _, f := range []uint32{0x02, 0x08} {
			if flags&f != 0 {
				p += 4
			}
		}
		defaultSize := uint32(0)
		if flags&0x10 != 0 && len(tfhd) >= p+4 {
			defaultSize = binary.BigEndian.Uint32(tfhd[p : p+4])
		}
		trun := find(traf, "trun")
		if len(trun) < 8 {
			return false
		}
		tf := binary.BigEndian.Uint32(trun[0:4]) & 0xffffff
		if tf&0x01 == 0 || binary.BigEndian.Uint32(trun[4:8]) == 0 {
			return false
		}
		q := 8
		if len(trun) < q+4 {
			return false
		}
		offset := int(int32(binary.BigEndian.Uint32(trun[q : q+4])))
		q += 4
		if tf&0x04 != 0 {
			q += 4
		}
		if tf&0x100 != 0 {
			q += 4
		}
		size := defaultSize
		if tf&0x200 != 0 {
			if len(trun) < q+4 {
				return false
			}
			size = binary.BigEndian.Uint32(trun[q : q+4])
		}
		// The data offset counts from the start of moof; mdat follows it directly.
		start := offset - len(moof)
		if start < 8 || size == 0 || start+int(size) > len(mdat) {
			return false
		}
		sample = mdat[start : start+int(size)]
		return false
	})
	return sample
}

// fixHVCC returns header (ftyp + moov) with the video track's hvcC rebuilt from the
// parameter sets in the first video sample of the fragment, or header itself when it is not
// HEVC or nothing differs.
func fixHVCC(header, moof, mdat []byte, id uint32) []byte {
	moovAt := -1
	for p := 0; p+8 <= len(header); {
		size := int(binary.BigEndian.Uint32(header[p : p+4]))
		if size < 8 || p+size > len(header) {
			return header
		}
		if string(header[p+4:p+8]) == "moov" {
			moovAt = p
			break
		}
		p += size
	}
	if moovAt < 0 {
		return header
	}
	moovSize := int(binary.BigEndian.Uint32(header[moovAt : moovAt+4]))
	sample := firstSample(moof, mdat, id)
	if sample == nil {
		return header
	}
	moov, ok := rewriteBox(header[moovAt:moovAt+moovSize],
		[]string{"trak", "mdia", "minf", "stbl", "stsd", "hvc1|hev1", "hvcC"},
		func(hvcc []byte) []byte {
			if len(hvcc) < 23 {
				return nil
			}
			return rebuildHVCC(hvcc, hevcParamSets(sample, int(hvcc[21]&3)+1))
		})
	if !ok {
		return header
	}
	out := make([]byte, 0, len(header)-moovSize+len(moov))
	out = append(out, header[:moovAt]...)
	out = append(out, moov...)
	return append(out, header[moovAt+moovSize:]...)
}

// isHEVCInit reports whether an init segment's moov carries an hvcC box.
func isHEVCInit(moov []byte) bool {
	return bytes.Contains(moov, []byte("hvcC"))
}
