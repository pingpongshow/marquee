package playback

import (
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// At 23.976 fps a keyframe "SegmentSeconds after the previous one" lands a frame late every
// time, so segments ran 6.006 s and drifted behind the playlist. ForceKeyFrames keeps every
// keyframe within a frame of the grid, here 30 segments into a run started mid-file.
func TestForceKeyFramesStayOnGrid(t *testing.T) {
	ffmpeg, err := exec.LookPath("ffmpeg")
	if err != nil {
		t.Skip("no ffmpeg")
	}
	ffprobe, err := exec.LookPath("ffprobe")
	if err != nil {
		t.Skip("no ffprobe")
	}
	dir := t.TempDir()
	src, out := filepath.Join(dir, "src.mkv"), filepath.Join(dir, "out.mkv")
	if b, err := exec.Command(ffmpeg, "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=24000/1001",
		"-t", "200", "-c:v", "libx264", "-preset", "ultrafast", "-g", "600", src).CombinedOutput(); err != nil {
		t.Skipf("can't build sample: %v %s", err, b)
	}
	start := float64(3 * SegmentSeconds)
	if b, err := exec.Command(ffmpeg, "-v", "error", "-ss", strconv.FormatFloat(start, 'f', 3, 64), "-t", "182", "-copyts", "-i", src,
		"-c:v", "libx264", "-preset", "ultrafast", "-sc_threshold", "0", "-force_key_frames", ForceKeyFrames, out).CombinedOutput(); err != nil {
		t.Fatalf("encode: %v %s", err, b)
	}
	b, err := exec.Command(ffprobe, "-v", "error", "-select_streams", "v", "-show_entries", "packet=pts_time,flags",
		"-of", "csv=p=0", out).Output()
	if err != nil {
		t.Fatal(err)
	}
	var keys []float64
	for _, line := range strings.Split(strings.TrimSpace(string(b)), "\n") {
		pts, flags, _ := strings.Cut(line, ",")
		if strings.Contains(flags, "K") {
			v, _ := strconv.ParseFloat(pts, 64)
			keys = append(keys, v)
		}
	}
	if len(keys) < 30 {
		t.Fatalf("%d keyframes, want 30 or more: %v", len(keys), keys)
	}
	frame := 1001.0 / 24000
	for k, v := range keys[:30] {
		if off := v - keys[0] - float64(k*SegmentSeconds); off < -0.001 || off > frame {
			t.Fatalf("keyframe %d at %.3f s is %.3f s off the %d s grid (all: %v)", k, v, off, SegmentSeconds, keys[:30])
		}
	}
}
