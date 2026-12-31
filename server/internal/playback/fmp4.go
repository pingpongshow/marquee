package playback

import (
	"bufio"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
)

// Fragmented-MP4 helpers for keyframe-aligned HLS when video is copied (D48).
//
// FFmpeg writes one fragmented MP4 stream (a fragment per video keyframe) to a pipe;
// splitFragments groups the fragments into the HLS segments of the session's plan. A
// fragment's shown time decides its segment, so the same segment always gets the same
// fragments, whether it was produced in one run or after a seek restarted FFmpeg.

type box struct {
	typ  string
	data []byte // the whole box, header included
}

// readBox reads one top-level box.
func readBox(r io.Reader) (box, error) {
	var hdr [8]byte
	if _, err := io.ReadFull(r, hdr[:]); err != nil {
		return box{}, err
	}
	size := uint64(binary.BigEndian.Uint32(hdr[:4]))
	typ := string(hdr[4:8])
	head := hdr[:]
	if size == 1 {
		var ext [8]byte
		if _, err := io.ReadFull(r, ext[:]); err != nil {
			return box{}, err
		}
		size = binary.BigEndian.Uint64(ext[:])
		head = append(append([]byte{}, hdr[:]...), ext[:]...)
	}
	if size < uint64(len(head)) || size > 1<<31 {
		return box{}, fmt.Errorf("bad %q box size %d", typ, size)
	}
	data := make([]byte, size)
	copy(data, head)
	if _, err := io.ReadFull(r, data[len(head):]); err != nil {
		return box{}, err
	}
	return box{typ: typ, data: data}, nil
}

// children iterates the child boxes inside payload.
func children(payload []byte, fn func(typ string, body []byte) bool) {
	for len(payload) >= 8 {
		size := int(binary.BigEndian.Uint32(payload[:4]))
		typ := string(payload[4:8])
		hdr := 8
		if size == 1 && len(payload) >= 16 {
			size = int(binary.BigEndian.Uint64(payload[8:16]))
			hdr = 16
		} else if size == 0 {
			size = len(payload)
		}
		if size < hdr || size > len(payload) {
			return
		}
		if !fn(typ, payload[hdr:size]) {
			return
		}
		payload = payload[size:]
	}
}

func find(payload []byte, path ...string) []byte {
	cur := payload
	for _, p := range path {
		var next []byte
		children(cur, func(typ string, body []byte) bool {
			if typ == p {
				next = body
				return false
			}
			return true
		})
		if next == nil {
			return nil
		}
		cur = next
	}
	return cur
}

// videoTrack returns the track ID and timescale of the first video track in a moov box.
func videoTrack(moov []byte) (id uint32, timescale uint32, err error) {
	children(moov[8:], func(typ string, trak []byte) bool {
		if typ != "trak" {
			return true
		}
		hdlr := find(trak, "mdia", "hdlr")
		if len(hdlr) < 12 || string(hdlr[8:12]) != "vide" {
			return true
		}
		tkhd := find(trak, "tkhd")
		mdhd := find(trak, "mdia", "mdhd")
		if len(tkhd) < 24 || len(mdhd) < 24 {
			return true
		}
		if tkhd[0] == 1 {
			id = binary.BigEndian.Uint32(tkhd[20:24])
		} else {
			id = binary.BigEndian.Uint32(tkhd[12:16])
		}
		if mdhd[0] == 1 {
			timescale = binary.BigEndian.Uint32(mdhd[20:24])
		} else {
			timescale = binary.BigEndian.Uint32(mdhd[12:16])
		}
		return false
	})
	if id == 0 || timescale == 0 {
		return 0, 0, errors.New("no video track in moov")
	}
	return id, timescale, nil
}

// fragmentTime returns the base decode time of track id in a moof box, in seconds.
func fragmentTime(moof []byte, id, timescale uint32) (float64, bool) {
	var t float64
	found := false
	children(moof[8:], func(typ string, traf []byte) bool {
		if typ != "traf" {
			return true
		}
		tfhd := find(traf, "tfhd")
		if len(tfhd) < 8 || binary.BigEndian.Uint32(tfhd[4:8]) != id {
			return true
		}
		tfdt := find(traf, "tfdt")
		switch {
		case len(tfdt) >= 12 && tfdt[0] == 1:
			// Signed: a copied stream that starts before zero (B-frame delay, an edit list in
			// the source) has a negative first decode time, which FFmpeg writes wrapped. Read
			// unsigned, it filed the film's opening seconds as its last segment.
			t = float64(int64(binary.BigEndian.Uint64(tfdt[4:12]))) / float64(timescale)
			found = true
		case len(tfdt) >= 8:
			t = float64(binary.BigEndian.Uint32(tfdt[4:8])) / float64(timescale)
			found = true
		}
		return false
	})
	return t, found
}

// shownTime returns when the first frame of track id in a moof box is shown, in seconds: its
// decode time plus its composition offset. That frame is the fragment's keyframe, so this is
// the time the plan lists it under.
func shownTime(moof []byte, id, timescale uint32) (float64, bool) {
	t, ok := fragmentTime(moof, id, timescale)
	if !ok {
		return 0, false
	}
	children(moof[8:], func(typ string, traf []byte) bool {
		if typ != "traf" {
			return true
		}
		tfhd := find(traf, "tfhd")
		if len(tfhd) < 8 || binary.BigEndian.Uint32(tfhd[4:8]) != id {
			return true
		}
		if offset, ok := firstCompositionOffset(find(traf, "trun")); ok {
			t += float64(offset) / float64(timescale)
		}
		return false
	})
	return t, true
}

// firstCompositionOffset reads the first sample's composition time offset from a trun box's
// body; false when it has none (no reordered frames).
func firstCompositionOffset(trun []byte) (int32, bool) {
	if len(trun) < 8 || binary.BigEndian.Uint32(trun[4:8]) == 0 {
		return 0, false
	}
	flags := binary.BigEndian.Uint32(trun[:4]) & 0xFFFFFF
	if flags&0x800 == 0 {
		return 0, false
	}
	at := 8
	// Before it: data offset, first sample's flags, then that sample's duration, size, flags.
	for _, field := range []uint32{0x1, 0x4, 0x100, 0x200, 0x400} {
		if flags&field != 0 {
			at += 4
		}
	}
	if len(trun) < at+4 {
		return 0, false
	}
	return int32(binary.BigEndian.Uint32(trun[at : at+4])), true
}

// boundaryTolerance absorbs small differences between a keyframe's time in the plan (the
// file's index) and in the fragment FFmpeg wrote. B-frame reordering isn't among them: it can
// be longer than this, so fragments are placed by shownTime.
const boundaryTolerance = 0.3

// segmentFor returns the plan segment that a fragment first shown at t belongs to.
func segmentFor(plan []float64, t float64) int {
	k := 0
	for k+1 < len(plan) && t >= plan[k+1]-boundaryTolerance {
		k++
	}
	return k
}

// splitFragments reads a fragmented MP4 stream and writes init.mp4 and <k>.m4s segment
// files into dir following plan (segment start times in seconds). Fragments before
// segment `first` are dropped (a seek restart begins at the keyframe before it). Each
// segment appears atomically once complete; the last one only if complete is true at EOF.
func splitFragments(r io.Reader, dir string, plan []float64, first int, complete func() bool) error {
	br := bufio.NewReaderSize(r, 1<<20)
	var header []byte // ftyp + moov
	var trackID, timescale uint32
	// HEVC: init.mp4 waits for the first fragment, whose keyframe may correct hvcC (fixHVCC).
	initPending := false
	var firstMoof []byte
	writeInit := func(mdat []byte) error {
		initPending = false
		if mdat != nil && firstMoof != nil {
			header = fixHVCC(header, firstMoof, mdat, trackID)
		}
		firstMoof = nil
		return writeAtomic(filepath.Join(dir, "init.mp4"), header)
	}
	cur := -1
	inSegment := 0 // fragments written to the current segment
	var f *os.File
	var w *bufio.Writer
	finish := func(keep bool) error {
		if f == nil {
			return nil
		}
		tmp := f.Name()
		err := w.Flush()
		if cerr := f.Close(); err == nil {
			err = cerr
		}
		f, w = nil, nil
		if err != nil || !keep {
			os.Remove(tmp)
			return err
		}
		return os.Rename(tmp, filepath.Join(dir, strconv.Itoa(cur)+".m4s"))
	}
	for {
		b, err := readBox(br)
		if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
			if initPending {
				if err := writeInit(nil); err != nil {
					finish(false)
					return err
				}
			}
			return finish(complete())
		}
		if err != nil {
			finish(false)
			return err
		}
		switch b.typ {
		case "ftyp", "moov":
			header = append(header, b.data...)
			if b.typ == "moov" {
				if trackID, timescale, err = videoTrack(b.data); err != nil {
					return err
				}
				if isHEVCInit(b.data) {
					initPending = true
				} else if err := writeInit(nil); err != nil {
					return err
				}
			}
			continue
		case "moof":
			if trackID == 0 {
				return errors.New("fragment before moov")
			}
			if initPending && firstMoof == nil {
				firstMoof = append([]byte(nil), b.data...)
			}
			// By when its keyframe is shown, as in the plan. By decode time, a keyframe decoded
			// well ahead (The Designer: 0.42 s) went into the segment before, and its own was
			// never made: playback stuck there.
			t, ok := shownTime(b.data, trackID, timescale)
			if ok {
				k := segmentFor(plan, t)
				if k < first {
					cur = -2 // still before the requested segment: drop
				} else if k != cur {
					if err := finish(cur >= 0); err != nil {
						return err
					}
					cur, inSegment = k, 0
					tmp, err := os.Create(filepath.Join(dir, strconv.Itoa(k)+".m4s.part"))
					if err != nil {
						return err
					}
					f, w = tmp, bufio.NewWriterSize(tmp, 1<<20)
				}
			}
			if cur >= 0 {
				// FFmpeg numbers fragments per run; number them by position in the plan so a
				// segment is byte-identical whichever run produced it.
				inSegment++
				setFragmentSequence(b.data, uint32(cur*1000+inSegment))
				clampNegativeDecodeTimes(b.data, trackID)
			}
		case "mdat":
			if initPending && firstMoof != nil {
				if err := writeInit(b.data); err != nil {
					finish(false)
					return err
				}
			}
		case "mfra":
			continue // end-of-file fragment index; not part of any segment
		}
		// moof, mdat and anything else (styp, sidx) go into the current segment.
		if w != nil && cur >= 0 {
			if _, err := w.Write(b.data); err != nil {
				finish(false)
				return err
			}
		}
	}
}

// clampNegativeDecodeTimes sets a negative base decode time (tfdt) of the audio tracks in a
// moof box to zero. Copied audio that starts just before zero (AAC priming, an edit list in
// the source) gets one in the opening fragment. Apple players accept it; Android's refuses
// the whole stream. Moving those first samples later by a few hundredths of a second is
// unnoticeable. The video track (videoID) is left alone: shifting it would make its first
// frames overlap the next fragment's.
func clampNegativeDecodeTimes(moof []byte, videoID uint32) {
	children(moof[8:], func(typ string, traf []byte) bool {
		if typ != "traf" {
			return true
		}
		if tfhd := find(traf, "tfhd"); len(tfhd) < 8 || binary.BigEndian.Uint32(tfhd[4:8]) == videoID {
			return true
		}
		if tfdt := find(traf, "tfdt"); len(tfdt) >= 12 && tfdt[0] == 1 && int64(binary.BigEndian.Uint64(tfdt[4:12])) < 0 {
			binary.BigEndian.PutUint64(tfdt[4:12], 0)
		}
		return true
	})
}

// setFragmentSequence rewrites the sequence number in a moof box's mfhd.
func setFragmentSequence(moof []byte, seq uint32) {
	children(moof[8:], func(typ string, body []byte) bool {
		if typ == "mfhd" && len(body) >= 8 {
			binary.BigEndian.PutUint32(body[4:8], seq)
			return false
		}
		return true
	})
}

func writeAtomic(path string, data []byte) error {
	tmp := path + ".part"
	if err := os.WriteFile(tmp, data, 0o644); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}
