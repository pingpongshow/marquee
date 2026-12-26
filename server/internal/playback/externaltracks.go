package playback

import (
	"fmt"
	"slices"
	"strings"
	"time"

	"marquee/internal/probe"
)

// The audio and subtitle tracks of a remote file (PLAY-8, LIVE-6). One audio track is in the
// stream; another one needs a new session. Text subtitles are all in the stream, as WebVTT
// renditions the player switches by itself (see externalsubs.go); an image subtitle has to be
// drawn into the video, so choosing one, or leaving it, needs a new session too.
//
// Tracks are named by their index in the file, which stays the same between sessions.

// SubtitlesOff is the subtitle index of a session without subtitles.
const SubtitlesOff = -1

// ExternalTracks are a remote file's tracks a viewer can choose from, and the ones playing.
type ExternalTracks struct {
	Audio, Subtitles []probe.Stream
	AudioIndex       int // -1 = the file has no audio
	SubtitleIndex    int // SubtitlesOff = none
}

// TrackChoice is what someone chose for a film or show on demand, kept for next time: the
// tracks' languages and titles, since another episode's tracks have other indexes. An empty
// language is no choice; "off" is subtitles off, "und" a track that doesn't say its language.
type TrackChoice struct {
	AudioLang, AudioTitle       string
	SubtitleLang, SubtitleTitle string
	SubtitleForced              *bool
}

// textSubtitles are the codecs FFmpeg makes into WebVTT.
var textSubtitles = map[string]bool{"subrip": true, "srt": true, "ass": true, "ssa": true, "mov_text": true, "webvtt": true, "text": true}

func isImageSubtitle(st *probe.Stream) bool { return (&SubtitleStream{Codec: st.Codec}).IsImage() }

func streamAt(list []probe.Stream, index int) *probe.Stream {
	for i := range list {
		if list[i].Index == index {
			return &list[i]
		}
	}
	return nil
}

// Subtitle returns the subtitle playing, or nil.
func (t *ExternalTracks) Subtitle() *probe.Stream { return streamAt(t.Subtitles, t.SubtitleIndex) }

// Choice describes the tracks chosen by index (nil = not chosen now), to be remembered. An
// index the file doesn't have is ignored.
func (t *ExternalTracks) Choice(audio, subtitle *int) TrackChoice {
	var c TrackChoice
	lang := func(st *probe.Stream) string {
		if st.Language == "" {
			return undLang
		}
		return st.Language
	}
	if audio != nil {
		if st := streamAt(t.Audio, *audio); st != nil {
			c.AudioLang, c.AudioTitle = lang(st), st.Title
		}
	}
	if subtitle != nil {
		if *subtitle < 0 {
			c.SubtitleLang = "off"
		} else if st := streamAt(t.Subtitles, *subtitle); st != nil {
			forced := st.Forced
			c.SubtitleLang, c.SubtitleTitle, c.SubtitleForced = lang(st), st.Title, &forced
		}
	}
	return c
}

// pickExternalTracks lists the file's tracks and picks the ones to play: those asked for,
// else those like the ones remembered, else by the person's languages and subtitle mode, as
// for a library file.
func pickExternalTracks(res *probe.Result, r ExternalRequest) *ExternalTracks {
	t := &ExternalTracks{AudioIndex: -1, SubtitleIndex: SubtitlesOff}
	for _, st := range res.Streams {
		switch {
		case st.Kind == "audio":
			t.Audio = append(t.Audio, st)
		case st.Kind == "subtitle" && (textSubtitles[st.Codec] || isImageSubtitle(&st)):
			t.Subtitles = append(t.Subtitles, st)
		}
	}
	info := func(st *probe.Stream) (string, string, bool) { return st.Language, st.Title, st.Forced }

	var audio *probe.Stream
	if r.AudioIndex != nil {
		audio = streamAt(t.Audio, *r.AudioIndex)
	}
	if audio == nil && r.Remembered.AudioLang != "" {
		audio = rememberedTrack(t.Audio, r.Remembered.AudioLang, r.Remembered.AudioTitle, nil, info)
	}
	if audio == nil {
		audio = audioIn(res, r.AudioLang)
	}
	if audio == nil {
		audio = res.Audio()
	}
	if audio != nil {
		t.AudioIndex = audio.Index
	}
	if r.ItemID > 0 {
		return t // standing in for a library film, whose player lists the library file's subtitles
	}

	if r.SubtitleIndex != nil {
		if *r.SubtitleIndex < 0 {
			return t
		}
		if st := streamAt(t.Subtitles, *r.SubtitleIndex); st != nil {
			t.SubtitleIndex = st.Index
			return t
		}
	}
	// Not asked for: text first, and an image subtitle only for a player that can turn it off
	// again, since it is drawn into the video.
	subs := textFirst(t.Subtitles, func(st probe.Stream) string { return st.Codec })
	if !r.BurnSubtitles {
		subs = slices.DeleteFunc(subs, func(st probe.Stream) bool { return isImageSubtitle(&st) })
	}
	auto := Request{UserAudioLang: canonicalLang(r.AudioLang), UserSubLang: canonicalLang(r.SubtitleLang), UserSubMode: r.SubtitleMode}
	switch l := r.Remembered.SubtitleLang; l {
	case "":
	case "off":
		return t
	default:
		if st := rememberedTrack(subs, l, r.Remembered.SubtitleTitle, r.Remembered.SubtitleForced, info); st != nil {
			t.SubtitleIndex = st.Index
			return t
		}
		if l != undLang {
			auto.UserSubMode, auto.UserSubLang = "always", canonicalLang(l)
		}
	}
	if st := autoSubtitle(subs, auto, audio, func(st *probe.Stream) (string, bool) { return canonicalLang(st.Language), st.Forced }); st != nil {
		t.SubtitleIndex = st.Index
	}
	return t
}

// renditions are the text subtitles as HLS renditions, each with a name of its own (players
// tell tracks apart by it).
func (t *ExternalTracks) renditions() []SubtitleRendition {
	var out []SubtitleRendition
	used := map[string]bool{}
	for n, st := range t.Subtitles {
		if isImageSubtitle(&st) {
			continue
		}
		name, title := "", strings.TrimSpace(st.Title)
		if st.Language != "" && st.Language != undLang {
			name = languageLabel(st.Language)
		}
		switch {
		case name == "":
			name = title
		case title != "" && !strings.Contains(strings.ToLower(title), strings.ToLower(name)):
			name += " – " + title
		case title != "":
			name = title
		}
		if name == "" {
			name = fmt.Sprintf("Track %d", n+1)
		}
		if st.HearingImpaired && !strings.Contains(strings.ToLower(name), "sdh") {
			name += " (SDH)"
		}
		if st.Forced && !strings.Contains(strings.ToLower(name), "forced") {
			name += " (Forced)"
		}
		base := name
		for i := 2; used[strings.ToLower(name)]; i++ {
			name = fmt.Sprintf("%s (%d)", base, i)
		}
		used[strings.ToLower(name)] = true
		out = append(out, SubtitleRendition{ID: int64(st.Index), Language: st.Language, Title: name, Forced: st.Forced})
	}
	return out
}

// Probes of remote files are kept for a while, so choosing another track doesn't read the
// file's header from its source again.
const (
	keepProbe = time.Hour
	maxProbes = 50
)

type keptProbe struct {
	res *probe.Result
	at  time.Time
}

func (m *Manager) keptProbe(url string) *probe.Result {
	m.probeMu.Lock()
	defer m.probeMu.Unlock()
	if p, ok := m.probes[url]; ok && time.Since(p.at) < keepProbe {
		return p.res
	}
	return nil
}

func (m *Manager) keepProbe(url string, res *probe.Result) {
	m.probeMu.Lock()
	defer m.probeMu.Unlock()
	if m.probes == nil {
		m.probes = map[string]keptProbe{}
	}
	for u, p := range m.probes {
		if time.Since(p.at) >= keepProbe {
			delete(m.probes, u)
		}
	}
	for len(m.probes) >= maxProbes {
		oldest := ""
		for u, p := range m.probes {
			if oldest == "" || p.at.Before(m.probes[oldest].at) {
				oldest = u
			}
		}
		delete(m.probes, oldest)
	}
	m.probes[url] = keptProbe{res: res, at: time.Now()}
}
