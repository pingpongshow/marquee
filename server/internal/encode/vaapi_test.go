package encode

import (
	"strings"
	"testing"
)

func TestVideoArgsVAAPI(t *testing.T) {
	cases := []struct {
		v    Video
		want string
	}{
		{Video{Encoder: "vaapi", Codec: "hevc", Quality: "balanced"}, "-c:v hevc_vaapi -rc_mode CQP -qp 24"},
		{Video{Encoder: "vaapi", Codec: "h264", Kbps: 4000}, "-c:v h264_vaapi -rc_mode VBR -b:v 4000k -maxrate 6000k -bufsize 8000k"},
		// A capped constant quality becomes the target bitrate, as on Quick Sync.
		{Video{Encoder: "vaapi", Codec: "hevc", Quality: "high", MaxKbps: 3000, TenBit: true}, "-c:v hevc_vaapi -rc_mode VBR -profile:v main10 -b:v 3000k"},
	}
	for _, c := range cases {
		if got := strings.Join(c.v.Args(), " "); !strings.HasPrefix(got, c.want) || strings.Contains(got, "-preset") {
			t.Errorf("%+v:\n got %s\nwant %s…", c.v, got, c.want)
		}
	}
	if got := strings.Join(HWInit("vaapi", Device("vaapi", "/dev/dri/q", "/dev/dri/v")), " "); got != "-init_hw_device vaapi=va:/dev/dri/v -filter_hw_device va" {
		t.Errorf("HWInit: %s", got)
	}
	if got := strings.Join(PixelFormat("vaapi", false), ","); got != "format=nv12,hwupload" {
		t.Errorf("8-bit: %s", got)
	}
	if got := strings.Join(PixelFormat("vaapi", true), ","); got != "format=p010le,hwupload" {
		t.Errorf("10-bit: %s", got)
	}
	if got := strings.Join(PixelFormat("qsv", false), ","); got != "format=yuv420p,hwupload=extra_hw_frames=64,format=qsv" {
		t.Errorf("Quick Sync unchanged: %s", got)
	}
}
