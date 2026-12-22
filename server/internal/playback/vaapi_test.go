package playback

import (
	"strings"
	"testing"
)

func TestJobArgsVAAPI(t *testing.T) {
	// HEVC 10-bit to H.264 for a browser: decoded, scaled and encoded on the GPU.
	j := Job{Input: "/m/a.mkv", Decision: Decide(archer(), chrome, Limits{}), VideoIndex: 0, VideoCodec: "hevc", AudioIndex: 4, SubIndex: -1,
		Dir: "/t", Encoder: "vaapi", VAAPIDevice: "/dev/dri/renderD129", Preset: "balanced"}
	cmd := strings.Join(j.Args(), " ")
	for _, want := range []string{"-init_hw_device vaapi=va:/dev/dri/renderD129 -filter_hw_device va -hwaccel vaapi -hwaccel_device va -hwaccel_output_format vaapi",
		"[0:0]scale_vaapi=w=-2:h=1080:format=nv12[v]", "-c:v h264_vaapi -rc_mode VBR", "-force_key_frames expr:gte(t,n_forced*6-0.001)"} {
		if !strings.Contains(cmd, want) {
			t.Errorf("missing %q in\n%s", want, cmd)
		}
	}
	if strings.Contains(cmd, "-preset") {
		t.Errorf("VA-API has no presets:\n%s", cmd)
	}
	// Burning PGS subtitles: CPU decode and overlay, then NV12 uploaded to the device.
	m := archer()
	m.Subtitle = &SubtitleStream{Codec: "hdmv_pgs_subtitle", Index: 2}
	j.Decision = Decide(m, chrome, Limits{})
	j.SubIndex, j.SubImage = 2, true
	cmd = strings.Join(j.Args(), " ")
	if strings.Contains(cmd, "-hwaccel") || !strings.Contains(cmd, "-init_hw_device vaapi=va:/dev/dri/renderD129 -filter_hw_device va -copyts") ||
		!strings.Contains(cmd, "[0:0][0:2]overlay=eof_action=pass,scale=-2:1080,format=nv12,hwupload[v]") {
		t.Errorf("burn-in graph wrong:\n%s", cmd)
	}
	// A codec VA-API may not decode (VC-1) is decoded on the CPU and uploaded.
	j = Job{Input: "/m/a.mkv", Decision: Decide(archer(), chrome, Limits{}), VideoIndex: 0, VideoCodec: "vc1", AudioIndex: 4, SubIndex: -1,
		Dir: "/t", Encoder: "vaapi", VAAPIDevice: "/dev/dri/renderD128"}
	if cmd = strings.Join(j.Args(), " "); strings.Contains(cmd, "-hwaccel") || !strings.Contains(cmd, "scale=-2:1080,format=nv12,hwupload[v]") {
		t.Errorf("CPU decode:\n%s", cmd)
	}
}

func TestEncodersAvailableVAAPI(t *testing.T) {
	order := []string{"nvenc", "qsv", "vaapi", "software"}
	if got := (Encoders{VAAPIDevice: "/dev/dri/renderD128"}).Available(order); strings.Join(got, ",") != "vaapi,software" {
		t.Errorf("AMD: %v", got)
	}
	if got := (Encoders{QSVDevice: "/dev/dri/renderD128", VAAPIDevice: "/dev/dri/renderD128"}).Available(order); strings.Join(got, ",") != "qsv,vaapi,software" {
		t.Errorf("Intel: %v", got)
	}
	if got := (Encoders{}).Available(order); strings.Join(got, ",") != "software" {
		t.Errorf("none: %v", got)
	}
}
