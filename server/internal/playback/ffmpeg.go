package playback

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"marquee/internal/encode"
)

// SegmentSeconds is the HLS segment length. Transcodes force keyframes on these boundaries
// so the playlist (which we generate) and FFmpeg's output always agree.
const SegmentSeconds = 6

// Encoders records which hardware encoders work on this machine.
type Encoders struct {
	NVENC     bool
	QSVDevice string // e.g. /dev/dri/renderD128, "" if Quick Sync is unavailable
	// VAAPIDevice is the render device VA-API encodes on (AMD, or Intel through its VA-API
	// driver), "" if VA-API is unavailable.
	VAAPIDevice string
}

// renderDevices are the render devices tried for Quick Sync and VA-API, first that works.
var renderDevices = []string{"/dev/dri/renderD128", "/dev/dri/renderD129", "/dev/dri/renderD130"}

// DetectEncoders test-encodes a fraction of a second with each hardware encoder.
func DetectEncoders(ctx context.Context, ffmpeg string) Encoders {
	var e Encoders
	run := func(args ...string) bool {
		ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
		defer cancel()
		base := []string{"-hide_banner", "-v", "error"}
		return exec.CommandContext(ctx, ffmpeg, append(base, args...)...).Run() == nil
	}
	test := []string{"-f", "lavfi", "-i", "testsrc2=size=320x180:rate=10:duration=0.5"}
	e.NVENC = run(append(test, "-c:v", "h264_nvenc", "-f", "null", "-")...)
	for _, dev := range renderDevices {
		if _, err := os.Stat(dev); err != nil {
			continue
		}
		args := append([]string{"-init_hw_device", "qsv=qs:" + dev, "-filter_hw_device", "qs"}, test...)
		if run(append(args, "-vf", "hwupload=extra_hw_frames=16,format=qsv", "-c:v", "h264_qsv", "-f", "null", "-")...) {
			e.QSVDevice = dev
			break
		}
	}
	for _, dev := range renderDevices {
		if _, err := os.Stat(dev); err != nil {
			continue
		}
		args := append([]string{"-init_hw_device", "vaapi=va:" + dev, "-filter_hw_device", "va"}, test...)
		if run(append(args, "-vf", "format=nv12,hwupload", "-c:v", "h264_vaapi", "-f", "null", "-")...) {
			e.VAAPIDevice = dev
			break
		}
	}
	slog.Info("hardware encoders", "nvenc", e.NVENC, "qsv", e.QSVDevice != "", "vaapi", e.VAAPIDevice != "")
	return e
}

// Available returns the configured encoder order filtered to what works here.
func (e Encoders) Available(order []string) []string {
	var out []string
	for _, k := range order {
		switch {
		case k == "nvenc" && e.NVENC, k == "qsv" && e.QSVDevice != "", k == "vaapi" && e.VAAPIDevice != "", k == "software":
			out = append(out, k)
		}
	}
	if len(out) == 0 || out[len(out)-1] != "software" {
		out = append(out, "software") // always the last resort
	}
	return out
}

// vaapiDecodes are the source codecs VA-API playback decodes on the GPU: those AMD and
// Intel drivers decode (AV1 and VP9 only on recent GPUs, so on the CPU here).
var vaapiDecodes = map[string]bool{"h264": true, "hevc": true, "mpeg2video": true}

// Job describes one FFmpeg run producing HLS for a session.
type Job struct {
	Input       string
	Decision    Decision
	VideoIndex  int // container stream index (-1 = none)
	AudioIndex  int
	SubIndex    int    // container stream index of a subtitle to burn (-1 = none)
	SubRelIndex int    // index among the file's subtitle streams (for the subtitles filter)
	SubExternal string // external subtitle file to burn
	// SubWidth and SubHeight, when set, fit a bitmap subtitle's pictures to the video's size: a
	// smaller encode often keeps the disc's subtitles, which would land outside it.
	SubWidth, SubHeight int
	SubImage            bool   // the subtitle to burn is a bitmap format (overlay) rather than text (libass)
	VideoCodec          string // source video codec (for stream-copy tagging)
	AudioCodec          string // source audio codec (for stream-copy fixes)
	// AudioChannels is the source audio's channel count (night mode's downmix needs it).
	AudioChannels int
	StartSegment  int
	Plan          []float64 // segment start times (seconds); nil = every SegmentSeconds
	Dir           string
	Encoder       string // nvenc, qsv, vaapi, software
	QSVDevice     string
	VAAPIDevice   string
	Preset        string // speed, balanced, quality
	// Timing offsets (PLAY-17), in ms: positive plays the audio / shows burned-in subtitles later.
	AudioOffsetMS, SubOffsetMS int
	// OutputFile, when set, writes one fast-start MP4 there (offline downloads) instead of
	// streaming fragments to stdout; progress is reported on stdout.
	OutputFile string
	// SubForceStyle restyles burned-in text subtitles (PLAY-20): a libass style override list
	// (see SubtitleStyle.ForceStyle); "" keeps FFmpeg's defaults.
	SubForceStyle string
	// InputArgs are input options for a remote Input (reconnecting, user agent), placed
	// before it.
	InputArgs []string
	// TextSubs are text subtitle streams (container indexes) written to WebVTT files in Dir
	// while the video is made (see externalsubs.go); SubRun numbers the run's files.
	TextSubs []int
	SubRun   int
}

func presetFor(encoder, p string) string {
	switch encoder {
	case "nvenc":
		return map[string]string{"speed": "p2", "balanced": "p4", "quality": "p6"}[p]
	case "qsv":
		return map[string]string{"speed": "veryfast", "balanced": "medium", "quality": "slow"}[p]
	case "vaapi":
		return "" // VA-API has no presets
	}
	return map[string]string{"speed": "superfast", "balanced": "veryfast", "quality": "fast"}[p]
}

// escapeFilterPath quotes a path (or any value) for use as a filter option inside an
// -filter_complex graph. FFmpeg unescapes twice: the graph parser first (where quoting keeps
// , [ ] ; literal, and a quote can only be written outside the quotes, as \'), then the
// option parser (where \ ' and : need a backslash).
func escapeFilterPath(p string) string {
	opt := strings.NewReplacer(`\`, `\\`, `'`, `\'`, `:`, `\:`).Replace(p)
	return "'" + strings.ReplaceAll(opt, `'`, `'\''`) + "'"
}

// forceStyle is the subtitles filter's force_style option, or "". Its commas separate
// style fields, so it's quoted like any other filter argument.
func (j Job) forceStyle() string {
	if j.SubForceStyle == "" {
		return ""
	}
	return ":force_style=" + escapeFilterPath(j.SubForceStyle)
}

// ForceKeyFrames places a transcode's keyframes, so segment boundaries, on the plan's
// fixed grid: the first frame, then the first frame at or after every SegmentSeconds from it.
var ForceKeyFrames = fmt.Sprintf("expr:gte(t,n_forced*%d-0.001)", SegmentSeconds)

// SegmentStart is where segment k begins, in seconds.
func (j Job) SegmentStart(k int) float64 {
	if k < len(j.Plan) {
		return j.Plan[k]
	}
	return float64(k * SegmentSeconds)
}

// Args builds the FFmpeg command line. The output is one fragmented MP4 stream on stdout
// (a fragment per keyframe, absolute timestamps); splitFragments cuts it into segments.
func (j Job) Args() []string {
	d := j.Decision
	start := j.SegmentStart(j.StartSegment)
	if d.VideoCopy && start > 0 {
		// Copying seeks to the keyframe at or before the time; aim just past the planned
		// keyframe so rounding can't land on the one before. Earlier fragments are dropped.
		start += 0.05
	}
	var a []string
	a = append(a, "-hide_banner", "-v", "warning", "-nostdin", "-y")

	burn := d.BurnSubtitle && (j.SubIndex >= 0 || j.SubExternal != "")
	// Full-GPU decoding unless frames need CPU work (subtitle overlay, or tone mapping off
	// NVIDIA). VA-API decodes on the GPU only codecs its drivers commonly decode: another
	// would come back as CPU frames its scaler can't take.
	gpuDecode := !d.VideoCopy && !burn && (j.Encoder == "nvenc" || (j.Encoder == "qsv" && !d.ToneMap) ||
		(j.Encoder == "vaapi" && !d.ToneMap && vaapiDecodes[j.VideoCodec]))
	if gpuDecode {
		switch j.Encoder {
		case "nvenc":
			a = append(a, "-hwaccel", "cuda", "-hwaccel_output_format", "cuda")
		case "qsv":
			a = append(a, "-init_hw_device", "qsv=qs:"+j.QSVDevice, "-filter_hw_device", "qs", "-hwaccel", "qsv", "-hwaccel_output_format", "qsv")
		case "vaapi":
			a = append(a, "-init_hw_device", "vaapi=va:"+j.VAAPIDevice, "-filter_hw_device", "va",
				"-hwaccel", "vaapi", "-hwaccel_device", "va", "-hwaccel_output_format", "vaapi")
		}
	} else if !d.VideoCopy {
		a = append(a, encode.HWInit(j.Encoder, encode.Device(j.Encoder, j.QSVDevice, j.VAAPIDevice))...)
	}
	a = append(a, j.InputArgs...)
	if start > 0 {
		a = append(a, "-ss", strconv.FormatFloat(start, 'f', 3, 64))
	}
	a = append(a, "-copyts", "-i", j.Input)
	imageExternal := burn && j.SubExternal != "" && isImageFile(j.SubExternal)
	if imageExternal {
		if start > 0 {
			a = append(a, "-ss", strconv.FormatFloat(start, 'f', 3, 64))
		}
		a = append(a, "-copyts", "-i", j.SubExternal)
	}
	// A shifted audio track is read from the file a second time, offset.
	audioInput := 0
	if j.AudioOffsetMS != 0 && j.AudioIndex >= 0 {
		audioInput = 1
		if imageExternal {
			audioInput = 2
		}
		if start > 0 {
			a = append(a, "-ss", strconv.FormatFloat(start, 'f', 3, 64))
		}
		a = append(a, "-itsoffset", strconv.FormatFloat(float64(j.AudioOffsetMS)/1000, 'f', 3, 64), "-copyts", "-i", j.Input)
	}

	// ---- video ----
	if j.VideoIndex >= 0 {
		if d.VideoCopy {
			a = append(a, "-map", fmt.Sprintf("0:%d", j.VideoIndex), "-c:v", "copy")
			if j.VideoCodec == "hevc" {
				a = append(a, "-tag:v", "hvc1") // Apple players reject hev1
			}
		} else {
			h := d.Height
			in := fmt.Sprintf("[0:%d]", j.VideoIndex)
			overlay := "" // second input for a bitmap subtitle overlay
			fit := ""     // scales it first
			var chain []string
			switch {
			case gpuDecode && j.Encoder == "nvenc" && d.ToneMap:
				chain = append(chain, fmt.Sprintf("scale_cuda=w=-2:h=%d:format=p010le", h),
					"tonemap_cuda=format=nv12:p=bt709:t=bt709:m=bt709:tonemap=bt2390:peak=100:desat=0")
			case gpuDecode && j.Encoder == "nvenc":
				chain = append(chain, fmt.Sprintf("scale_cuda=w=-2:h=%d:format=nv12", h))
			case gpuDecode && j.Encoder == "qsv":
				chain = append(chain, fmt.Sprintf("scale_qsv=w=-1:h=%d:format=nv12", h))
			case gpuDecode && j.Encoder == "vaapi":
				chain = append(chain, fmt.Sprintf("scale_vaapi=w=-2:h=%d:format=nv12", h))
			default:
				// CPU frames: draw subtitles at source size, tone map, scale, then hand the
				// frames to the hardware encoder.
				// Burned-in text subtitles are drawn against shifted timestamps to move them.
				subShift := j.SubOffsetMS != 0 && !imageExternal && !j.SubImage
				if burn && subShift {
					chain = append(chain, fmt.Sprintf("setpts=PTS-%.3f/TB", float64(j.SubOffsetMS)/1000))
				}
				if burn {
					switch {
					case imageExternal:
						overlay = "[1:0]"
					case j.SubExternal != "":
						chain = append(chain, "subtitles=f="+escapeFilterPath(j.SubExternal)+j.forceStyle())
					case j.SubImage:
						overlay = fmt.Sprintf("[0:%d]", j.SubIndex)
						if j.SubWidth > 0 && j.SubHeight > 0 {
							fit = fmt.Sprintf("%sscale=%d:%d[sub];", overlay, j.SubWidth, j.SubHeight)
							overlay = "[sub]"
						}
					default:
						chain = append(chain, fmt.Sprintf("subtitles=f=%s:si=%d", escapeFilterPath(j.Input), j.SubRelIndex)+j.forceStyle())
					}
				}
				if burn && subShift {
					chain = append(chain, fmt.Sprintf("setpts=PTS+%.3f/TB", float64(j.SubOffsetMS)/1000))
				}
				if d.ToneMap {
					chain = append(chain, "tonemapx=tonemap=bt2390:desat=0:peak=100:t=bt709:m=bt709:p=bt709:format=yuv420p")
				}
				chain = append(chain, fmt.Sprintf("scale=-2:%d", h))
				switch j.Encoder {
				case "nvenc":
					chain = append(chain, "format=yuv420p", "hwupload_cuda")
				case "vaapi":
					chain = append(chain, "format=nv12", "hwupload")
				default:
					chain = append(chain, "format=yuv420p")
					chain = append(chain, encode.Upload(j.Encoder)...)
				}
			}
			graph := in + strings.Join(chain, ",")
			if overlay != "" {
				graph = fit + in + overlay + "overlay=eof_action=pass," + strings.Join(chain, ",")
			}
			a = append(a, "-filter_complex", graph+"[v]", "-map", "[v]")
			kbps := d.VideoKbps
			rate := []string{"-b:v", fmt.Sprintf("%dk", kbps), "-maxrate", fmt.Sprintf("%dk", kbps*3/2), "-bufsize", fmt.Sprintf("%dk", kbps*2)}
			preset := presetFor(j.Encoder, j.Preset)
			switch j.Encoder {
			case "nvenc":
				codec := "h264_nvenc"
				if d.VideoCodec == "hevc" {
					codec = "hevc_nvenc"
				}
				a = append(a, "-c:v", codec, "-preset", preset, "-rc", "vbr", "-forced-idr", "1", "-spatial_aq", "1", "-no-scenecut", "1")
			case "qsv":
				codec := "h264_qsv"
				if d.VideoCodec == "hevc" {
					codec = "hevc_qsv"
				}
				// forced_idr: QSV otherwise ignores forced keyframes and keeps its own ~10 s GOP,
				// leaving some 6 s segments without a keyframe to start on.
				a = append(a, "-c:v", codec, "-preset", preset, "-look_ahead", "0", "-forced_idr", "1")
			case "vaapi":
				codec := "h264_vaapi"
				if d.VideoCodec == "hevc" {
					codec = "hevc_vaapi"
				}
				// VA-API makes each forced keyframe an IDR, so segments start on one.
				a = append(a, "-c:v", codec, "-rc_mode", "VBR")
			default:
				if d.VideoCodec == "hevc" {
					a = append(a, "-c:v", "libx265", "-preset", preset, "-x265-params", "log-level=error:scenecut=0")
				} else {
					a = append(a, "-c:v", "libx264", "-preset", preset, "-sc_threshold", "0", "-profile:v", "high")
				}
			}
			if d.VideoCodec == "hevc" {
				a = append(a, "-tag:v", "hvc1") // Apple players need hvc1
			}
			a = append(a, rate...)
			// A keyframe on the first frame and on the first frame at or after each multiple of
			// SegmentSeconds from it (FFmpeg's t counts from the first frame). Transcodes start
			// exactly on a segment boundary, so these stay on the plan's grid after seeks.
			// Counting from the previous keyframe instead made each segment a frame long at
			// 23.976 or 29.97 fps (6.006 s): the picture drifted 0.6 s every 100 segments
			// behind the playlist, and Apple TV, asking for picture it then found missing,
			// fetched segments behind the transcode and restarted it: brief freezes.
			if j.OutputFile == "" {
				a = append(a, "-force_key_frames", ForceKeyFrames)
			}
		}
	}

	// ---- audio ----
	if j.AudioIndex >= 0 {
		a = append(a, "-map", fmt.Sprintf("%d:%d", audioInput, j.AudioIndex))
		if d.AudioCopy {
			a = append(a, "-c:a", "copy")
			if strings.EqualFold(j.AudioCodec, "aac") {
				a = append(a, "-bsf:a", "aac_adtstoasc") // AAC from MPEG-TS has ADTS headers MP4 can't hold
			}
		} else {
			if d.NightMode {
				a = append(a, "-filter:a", NightModeFilter(j.AudioChannels))
			}
			a = append(a, "-c:a", "aac", "-ac", strconv.Itoa(d.AudioChannels), "-b:a", fmt.Sprintf("%dk", audioKbps(d.AudioChannels)))
		}
	}

	if j.OutputFile != "" {
		return append(a, "-sn", "-dn", "-map_metadata", "-1", "-max_muxing_queue_size", "4096",
			"-progress", "pipe:1", "-nostats", "-f", "mp4", "-movflags", "+faststart", j.OutputFile)
	}
	// frag_discont keeps absolute timestamps in each fragment (tfdt), so segments made after
	// a seek restart line up with the rest; without it they would restart at zero.
	// Copied AC3/EAC3 audio has no frame size until its first packets are parsed, and FFmpeg
	// refuses to write the header without it: delay_moov waits for them. Only then, because
	// delay_moov also shifts timestamps by an edit list, which differs between restarts
	// (after a seek) and made video segments jump.
	movflags := "+frag_keyframe+empty_moov+default_base_moof+frag_discont"
	if d.AudioCopy && (j.AudioCodec == "ac3" || j.AudioCodec == "eac3") {
		movflags = "+frag_keyframe+empty_moov+delay_moov+default_base_moof+frag_discont"
	}
	a = append(a, "-sn", "-dn", "-map_metadata", "-1", "-map_chapters", "-1",
		"-avoid_negative_ts", "disabled", "-max_muxing_queue_size", "4096",
		"-f", "mp4", "-movflags", movflags, "pipe:1")
	for _, index := range j.TextSubs {
		a = append(a, "-map", fmt.Sprintf("0:%d", index), "-c:s", "webvtt", "-flush_packets", "1", "-f", "webvtt",
			subtitleFile(j.Dir, index, j.SubRun))
	}
	return a
}

// nightModeDynamics quietens loud passages and lifts quiet ones (dynamic-range compression),
// then keeps the peaks below full scale.
const nightModeDynamics = "acompressor=threshold=-24dB:ratio=4:attack=10:release=250:makeup=6dB,alimiter=limit=0.95"

// NightModeFilter is the audio filter for night mode (dialogue boost): surround sources are
// downmixed to stereo with the centre (dialogue) channel lifted, then everything is
// compressed and limited. The source is first normalised to 5.1 (FFmpeg remixes any other
// layout, e.g. 7.1, 5.1(side), 4.0 or an unlabelled one), so the downmix never names a
// channel the source lacks. Stereo and mono sources are only compressed.
func NightModeFilter(sourceChannels int) string {
	if sourceChannels <= 2 {
		return nightModeDynamics
	}
	return "aformat=channel_layouts=5.1," +
		"pan=stereo|FL=0.5*FC+0.35*FL+0.25*BL|FR=0.5*FC+0.35*FR+0.25*BR," + nightModeDynamics
}

func isImageFile(p string) bool {
	switch strings.ToLower(filepath.Ext(p)) {
	case ".sup", ".idx", ".sub":
		return true
	}
	return false
}
