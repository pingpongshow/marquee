package vodsave

import (
	"context"
	"fmt"
	"strconv"
	"strings"

	"marquee/internal/i18n"
)

// Comparing a film's or episode's file on demand with the library's copy, to tell whether
// saving it would add something, upgrade the library's copy, or neither.

// Verdicts.
const (
	VerdictNone   = "none"   // not in the library
	VerdictBetter = "better" // the copy on demand is better: saving it upgrades the library's
	VerdictSame   = "same"   // about the same
	VerdictWorse  = "worse"  // the library's copy is better
)

// Quality is what a video file is, for comparing.
type Quality struct {
	Width, Height int
	Codec         string // ffprobe's name: h264, hevc, av1…
	HDR           string // "" = SDR; any other value is HDR (HDR10, hdr10plus, HLG, DV…)
	BitrateKbps   int    // the whole file's; 0 = unknown
}

// Known reports whether the video's size is known.
func (q Quality) Known() bool { return q.Width > 0 || q.Height > 0 }

// Tier is the standard resolution: 2160, 1080, 720, 576 or 480 (0 = unknown).
func (q Quality) Tier() int { return Resolution(q.Width, q.Height) }

// codecFactor is how much picture a codec gets from a bit, H.264 being 1: HEVC and AV1 need
// about two-thirds of H.264's bitrate for the same quality.
func codecFactor(codec string) float64 {
	switch strings.ToLower(codec) {
	case "hevc", "h265", "av1":
		return 1.5
	case "vp9":
		return 1.4
	case "mpeg4", "msmpeg4v3", "xvid", "divx":
		return 0.75
	case "mpeg2video", "mpeg1video":
		return 0.5
	}
	return 1
}

// effective is the bitrate in H.264 terms (0 = unknown).
func (q Quality) effective() float64 { return float64(q.BitrateKbps) * codecFactor(q.Codec) }

// minBitrateRatio is how much higher one copy's codec-adjusted bitrate must be, at the same
// resolution and dynamic range, to count as better.
const minBitrateRatio = 1.5

func codecName(c string) string {
	switch strings.ToLower(c) {
	case "h264", "avc":
		return "H.264"
	case "hevc", "h265":
		return "HEVC"
	case "av1":
		return "AV1"
	case "vp9":
		return "VP9"
	case "mpeg2video":
		return "MPEG-2"
	case "mpeg4":
		return "MPEG-4"
	case "":
		return ""
	}
	return strings.ToUpper(c)
}

func hdrName(h string) string {
	switch strings.ToLower(h) {
	case "":
		return ""
	case "hdr10":
		return "HDR10"
	case "hdr10plus", "hdr10+":
		return "HDR10+"
	case "hlg":
		return "HLG"
	case "dolby_vision", "dv", "dovi":
		return "Dolby Vision"
	}
	return "HDR"
}

// Summary is e.g. "1080p HEVC HDR10 8 Mb/s" ("" when nothing is known).
func (q Quality) Summary() string { return q.SummaryIn(context.Background()) }

// SummaryIn is Summary in the context's language.
func (q Quality) SummaryIn(ctx context.Context) string {
	var parts []string
	if t := q.Tier(); t > 0 {
		parts = append(parts, fmt.Sprintf("%dp", t))
	}
	if c := codecName(q.Codec); c != "" {
		parts = append(parts, c)
	}
	if h := hdrName(q.HDR); h != "" {
		parts = append(parts, h)
	}
	if q.BitrateKbps > 0 {
		parts = append(parts, mbps(ctx, q.BitrateKbps))
	}
	return strings.Join(parts, " ")
}

func mbps(ctx context.Context, kbps int) string {
	if kbps >= 10_000 {
		return i18n.T(ctx, "{rate} Mb/s", "rate", strconv.Itoa((kbps+500)/1000))
	}
	return i18n.T(ctx, "{rate} Mb/s", "rate", decimal(ctx, fmt.Sprintf("%.1f", float64(kbps)/1000)))
}

// decimal writes a number formatted with a decimal point ("2.5") the way the context's
// language does (2,5).
func decimal(ctx context.Context, s string) string {
	switch strings.SplitN(i18n.Lang(ctx), "-", 2)[0] {
	case "de", "es", "fr", "it", "nl", "pl", "pt", "ru", "uk":
		return strings.Replace(s, ".", ",", 1)
	}
	return s
}

// text is a sentence for people: an i18n key and the values of its {placeholders}, made
// into words in a person's language by in.
type text struct {
	key string
	kv  []any
}

// rate is a bitrate and its codec as a text's value ("8.0 Mb/s HEVC").
type rate struct {
	kbps  int
	codec string
}

func (t text) in(ctx context.Context) string {
	if t.key == "" {
		return ""
	}
	kv := make([]any, len(t.kv))
	for i, v := range t.kv {
		if r, ok := v.(rate); ok {
			v = mbps(ctx, r.kbps) + " " + codecName(r.codec)
		}
		kv[i] = v
	}
	return i18n.T(ctx, t.key, kv...)
}

// Compare says how the copy on demand (vod) compares with the library's (lib): resolution
// first, then HDR over SDR at the same resolution, then a codec-adjusted bitrate at least
// minBitrateRatio higher; else the same. The reason explains it.
func Compare(vod, lib Quality) (verdict, reason string) {
	v, why := compareText(vod, lib)
	return v, why.in(context.Background())
}

// compareText is Compare with the reason to show in a person's language.
func compareText(vod, lib Quality) (string, text) {
	if !lib.Known() {
		return VerdictSame, text{i18n.K("The library's copy's quality isn't known"), nil}
	}
	if !vod.Known() {
		return VerdictSame, text{i18n.K("The quality of the VOD copy isn't known"), nil}
	}
	// Resolutions are passed as text, so they read 2160p, not 2,160p.
	vt, lt := strconv.Itoa(vod.Tier()), strconv.Itoa(lib.Tier())
	switch {
	case vod.Tier() > lib.Tier():
		return VerdictBetter, text{i18n.K("Higher resolution ({this}p; the library's is {library}p)"), []any{"this", vt, "library", lt}}
	case vod.Tier() < lib.Tier():
		return VerdictWorse, text{i18n.K("The library's copy has a higher resolution ({library}p; this is {this}p)"), []any{"library", lt, "this", vt}}
	}
	vh, lh := vod.HDR != "", lib.HDR != ""
	switch {
	case vh && !lh:
		return VerdictBetter, text{i18n.K("{hdr} (the library's copy is SDR)"), []any{"hdr", hdrName(vod.HDR)}}
	case lh && !vh:
		return VerdictWorse, text{i18n.K("The library's copy is {hdr}; this is SDR"), []any{"hdr", hdrName(lib.HDR)}}
	}
	ve, le := vod.effective(), lib.effective()
	if ve <= 0 || le <= 0 {
		return VerdictSame, text{i18n.K("Both are {resolution}p"), []any{"resolution", vt}}
	}
	this, library := rate{vod.BitrateKbps, vod.Codec}, rate{lib.BitrateKbps, lib.Codec}
	switch {
	case ve >= le*minBitrateRatio:
		return VerdictBetter, text{i18n.K("Same resolution with a much higher bitrate for its codec ({this} vs {library})"), []any{"this", this, "library", library}}
	case le >= ve*minBitrateRatio:
		return VerdictWorse, text{i18n.K("The library's copy has a much higher bitrate for its codec ({library} vs {this})"), []any{"library", library, "this", this}}
	}
	return VerdictSame, text{i18n.K("Both are {resolution}p with a similar bitrate for their codecs"), []any{"resolution", vt}}
}

// better reports whether a is a better file than b (picking a library item's best file).
func better(a, b Quality) bool {
	v, _ := Compare(a, b)
	if v == VerdictSame && a.Known() && b.Known() && a.Tier() == b.Tier() {
		return a.effective() > b.effective()
	}
	return v == VerdictBetter || (!b.Known() && a.Known())
}
