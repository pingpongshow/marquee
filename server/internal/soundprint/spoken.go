package soundprint

import (
	"bytes"
	"context"
	"fmt"
	"log/slog"
	"os/exec"
	"strconv"
	"strings"
	"time"
	"unicode"

	"marquee/internal/i18n"
)

// ---------- Spoken language (PLAY-19) ----------
//
// Audio tracks of films and episodes whose files don't say what language they're in are heard
// by the sidecar (Whisper's language identification); a clear answer becomes the track's
// language, marked as detected, so track menus, remembered choices (PLAY-8) and the HLS
// renditions show it. A file is heard once while its size and time stay the same. A track whose
// title names its language ("Filipino", "Japanese 5.1") takes that language without being heard.

// SpokenConfidence is the least share of Whisper's odds, averaged over the stretches heard,
// for a detected language to be used.
const SpokenConfidence = 0.7

// spokenAttempts is how many runs try a track the sidecar fails on its own before it's left
// alone (until its file or the model changes).
const spokenAttempts = 3

// SpokenResult is one track's detected language (ISO 639-1, "" when nothing clear).
type SpokenResult struct {
	ID         string  `json:"id"`
	Language   string  `json:"language"`
	Confidence float64 `json:"confidence"`
	Heard      int     `json:"heard"`
	Agree      int     `json:"agree"` // stretches whose own most likely language it is
	Error      string  `json:"error"`
}

// SpokenClips is one track's stretches to hear: 16-bit little-endian mono PCM at SpeechRate.
type SpokenClips struct {
	ID    string   `json:"id"`
	Clips [][]byte `json:"clips"` // sent as base64
}

// SpokenLanguage hears up to 16 tracks' stretches, cut by the server so the sidecar needn't see
// the files (it's given only the music folder).
func (c *Client) SpokenLanguage(ctx context.Context, items []SpokenClips) (string, []SpokenResult, error) {
	var out struct {
		Model   string         `json:"model"`
		Results []SpokenResult `json:"results"`
	}
	err := c.post(ctx, "/spoken_language_clips", map[string]any{"items": items}, &out)
	return out.Model, out.Results, err
}

// What the sidecar hears of a track: stretches of speechClip seconds at these shares of its
// length (fewer when it's short), at SpeechRate. The same as soundprint/speech.py. Sidecars
// from analysis version 4 take eight stretches and decide by a majority of them; three often
// left a film unknown, two of them landing on music.
const (
	SpeechRate = 16000
	speechClip = 20.0
)

var (
	speechSpots  = []float64{0.15, 0.25, 0.35, 0.45, 0.55, 0.65, 0.75, 0.85}
	speechSpots3 = []float64{0.25, 0.5, 0.75} // sidecars before version 4 hear five at most
)

func speechSpotsFor(version int) []float64 {
	if version >= 4 {
		return speechSpots
	}
	return speechSpots3
}

func speechStarts(durationSec float64, spots []float64) []float64 {
	if durationSec <= speechClip {
		return []float64{0}
	}
	if durationSec <= speechClip*float64(len(spots)) {
		var out []float64
		for i := 0; float64(i+1)*speechClip <= durationSec && i < len(spots); i++ {
			out = append(out, float64(i)*speechClip)
		}
		return out
	}
	out := make([]float64, len(spots))
	for i, f := range spots {
		out[i] = max(0, durationSec*f-speechClip/2)
	}
	return out
}

// centreChannel reports whether a track's dialogue is best heard from its centre channel alone:
// surround mixes (5.1, 7.1) put it there, and folding in the music and effects of the other
// channels often left Whisper hearing no speech at all.
func centreChannel(channels int, layout string) bool {
	if channels < 5 {
		return false
	}
	switch strings.ToLower(layout) {
	case "", "5.0", "5.0(side)", "5.1", "5.1(side)", "6.1", "6.1(back)", "6.1(front)", "7.1", "7.1(wide)", "7.1(wide-side)", "7.1(top)":
		return true
	}
	return strings.Contains(layout, "5.1") || strings.Contains(layout, "7.1")
}

// speechVersion is the sidecar's spoken-language analysis version ("model#3" → 3): from 3 it
// takes stretches the server sends.
func speechVersion(id string) int {
	i := strings.LastIndexByte(id, '#')
	if i < 0 {
		return 0
	}
	n, _ := strconv.Atoi(id[i+1:])
	return n
}

// cutSpeech cuts a track's stretches with FFmpeg: one audio stream of the file, mono (its
// centre channel when centre is set), at SpeechRate. Stretches that can't be read are left
// out; an error only when none could be.
func (s *Service) cutSpeech(ctx context.Context, path string, stream int, durationMS int64, spots []float64, centre bool) ([][]byte, error) {
	var clips [][]byte
	var lastErr error
	cut := func(start float64, mono []string) ([]byte, error) {
		cctx, cancel := context.WithTimeout(ctx, 90*time.Second)
		defer cancel()
		args := []string{"-nostdin", "-v", "error", "-ss", strconv.FormatFloat(start, 'f', 2, 64),
			"-t", strconv.FormatFloat(speechClip, 'f', 2, 64), "-i", path, "-map", "0:" + strconv.Itoa(stream), "-vn"}
		args = append(append(args, mono...), "-ar", strconv.Itoa(SpeechRate), "-f", "s16le", "pipe:1")
		cmd := exec.CommandContext(cctx, s.FFmpeg, args...)
		var stderr bytes.Buffer
		cmd.Stderr = &stderr
		out, err := cmd.Output()
		if err != nil {
			return nil, fmt.Errorf("%v: %s", err, strings.TrimSpace(stderr.String()))
		}
		return out, nil
	}
	for _, start := range speechStarts(float64(durationMS)/1000, spots) {
		var out []byte
		var err error
		if centre {
			out, err = cut(start, []string{"-af", "pan=mono|c0=FC"})
			if err != nil && ctx.Err() == nil {
				centre = false // a layout without a centre channel after all: fold them all in
			}
		}
		if !centre {
			out, err = cut(start, []string{"-ac", "1"})
		}
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		if err != nil {
			lastErr = err
			continue
		}
		if len(out) > 0 {
			clips = append(clips, out)
		}
	}
	if len(clips) == 0 && lastErr != nil {
		return nil, lastErr
	}
	return clips, nil
}

// spokenPass hears the audio tracks of films, episodes and videos that have no language and
// haven't been heard by this model since their file last changed. A file FFmpeg can't read is
// kept as heard with no language, until it changes. A track the sidecar fails on its own is
// tried again on the next runs, spokenAttempts times in all; when it fails everything it was
// sent the fault is the sidecar's, so nothing is counted and the run stops.
func (s *Service) spokenPass(ctx context.Context, h Health) (string, error) {
	if speechVersion(h.Speech) < 3 || s.FFmpeg == "" {
		return "", nil
	}
	type todo struct {
		fileID, size, mtime, durationMS int64
		index, channels                 int
		path, layout, title             string
	}
	var list []todo
	rows, err := s.DB.QueryContext(ctx, `SELECT f.id, f.size, f.mtime, COALESCE(f.duration_ms, 0), st.stream_index, f.path,
		COALESCE(st.channels, 0), COALESCE(st.channel_layout, ''), COALESCE(st.title, '') FROM streams st
		JOIN media_files f ON f.id = st.file_id AND f.available = 1
		JOIN media_versions v ON v.id = f.version_id
		JOIN items i ON i.id = v.item_id AND i.type IN ('movie', 'episode', 'video') AND i.extra_type IS NULL
		WHERE st.kind = 'audio' AND COALESCE(st.language, '') IN ('', 'und') AND st.stream_index IS NOT NULL
		  AND NOT EXISTS (SELECT 1 FROM spoken_languages d WHERE d.file_id = f.id AND d.stream_index = st.stream_index
			AND d.size = f.size AND d.mtime = f.mtime AND d.model = ? AND (d.failures = 0 OR d.failures >= ?))
		ORDER BY i.added_at DESC, f.id, st.stream_index`, h.Speech, spokenAttempts)
	if err != nil {
		return "", err
	}
	for rows.Next() {
		var t todo
		if err := rows.Scan(&t.fileID, &t.size, &t.mtime, &t.durationMS, &t.index, &t.path, &t.channels, &t.layout, &t.title); err != nil {
			rows.Close()
			return "", err
		}
		list = append(list, t)
	}
	rows.Close()
	if len(list) == 0 {
		return "", nil
	}
	s.setPhase(i18n.K("Hearing which language audio tracks are in"), len(list))
	start := time.Now()
	found, unclear, unreadable, failed := 0, 0, 0, 0
	firstErr := ""
	record := func(t todo, lang string, confidence float64, model string) error {
		_, err := s.DB.ExecContext(ctx, `INSERT INTO spoken_languages (file_id, stream_index, size, mtime, language, confidence, model)
			VALUES (?, ?, ?, ?, NULLIF(?, ''), ?, ?)
			ON CONFLICT (file_id, stream_index) DO UPDATE SET size = excluded.size, mtime = excluded.mtime, language = excluded.language,
			confidence = excluded.confidence, model = excluded.model, failures = 0, checked_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')`,
			t.fileID, t.index, t.size, t.mtime, lang, confidence, model)
		return err
	}
	// A try the sidecar failed: counted while the file and the model are the same, else the first.
	recordFailure := func(t todo) error {
		_, err := s.DB.ExecContext(ctx, `INSERT INTO spoken_languages (file_id, stream_index, size, mtime, model, failures)
			VALUES (?, ?, ?, ?, ?, 1)
			ON CONFLICT (file_id, stream_index) DO UPDATE SET
			failures = CASE WHEN size = excluded.size AND mtime = excluded.mtime AND model = excluded.model THEN failures + 1 ELSE 1 END,
			size = excluded.size, mtime = excluded.mtime, language = NULL, confidence = 0, model = excluded.model,
			checked_at = strftime('%Y-%m-%dT%H:%M:%fZ', 'now')`,
			t.fileID, t.index, t.size, t.mtime, h.Speech)
		return err
	}
	setLanguage := func(t todo, lang string) error {
		_, err := s.DB.ExecContext(ctx, `UPDATE streams SET language = ?, language_detected = 1
			WHERE file_id = ? AND stream_index = ? AND kind = 'audio' AND COALESCE(language, '') IN ('', 'und')`, lang, t.fileID, t.index)
		return err
	}
	// Tracks whose titles name their language need no hearing.
	rest := list[:0:0]
	for _, t := range list {
		lang := titleLanguage(t.title)
		if lang == "" {
			rest = append(rest, t)
			continue
		}
		if err := record(t, lang, 1, h.Speech); err != nil {
			return "", err
		}
		if err := setLanguage(t, lang); err != nil {
			return "", err
		}
		found++
	}
	list = rest
	version := speechVersion(h.Speech)
	spots := speechSpotsFor(version)
	batch := 4
	if len(spots) > 4 {
		batch = 2 // eight stretches a track: keep each request to a few megabytes
	}
	for i := 0; i < len(list); i += batch {
		if ctx.Err() != nil {
			return "", ctx.Err()
		}
		if !s.Enabled() {
			break
		}
		chunk := list[i:min(i+batch, len(list))]
		var items []SpokenClips
		var sent []todo
		for _, t := range chunk {
			clips, err := s.cutSpeech(ctx, t.path, t.index, t.durationMS, spots, centreChannel(t.channels, t.layout))
			if ctx.Err() != nil {
				return "", ctx.Err()
			}
			if err != nil {
				unreadable++
				if firstErr == "" {
					firstErr = "reading " + t.path + ": " + err.Error()
				}
				if err := record(t, "", 0, h.Speech); err != nil {
					return "", err
				}
				continue
			}
			items = append(items, SpokenClips{ID: strconv.Itoa(len(items)), Clips: clips})
			sent = append(sent, t)
		}
		if len(items) > 0 {
			model, results, err := s.Client.SpokenLanguage(ctx, items)
			if err != nil {
				return "", fmt.Errorf("spoken language after %d of %d tracks: %w", i, len(list), err)
			}
			// Answers are matched to tracks by the id sent, not by their place in the list; a
			// track with no answer counts as one the sidecar failed.
			byID := map[string]SpokenResult{}
			for _, r := range results {
				byID[r.ID] = r
			}
			var failedTracks []todo
			sidecarErr := ""
			for j, t := range sent {
				r, ok := byID[items[j].ID]
				switch {
				case !ok:
					r.Error = "no answer for the track"
					fallthrough
				case r.Error != "":
					failedTracks = append(failedTracks, t)
					sidecarErr = r.Error
					if firstErr == "" {
						firstErr = "Soundprint: " + r.Error
					}
				case r.Language != "" && r.Agree >= 2 && r.Confidence >= SpokenConfidence:
					lang := SpokenCode(r.Language)
					if err := record(t, lang, r.Confidence, model); err != nil {
						return "", err
					}
					if err := setLanguage(t, lang); err != nil {
						return "", err
					}
					found++
				default:
					unclear++
					if err := record(t, "", r.Confidence, model); err != nil {
						return "", err
					}
				}
			}
			failed += len(failedTracks)
			// The sidecar failed every one of several tracks: the fault is its own, so the tries
			// aren't counted against the tracks, and the run stops rather than go through the rest.
			if len(failedTracks) == len(sent) && len(sent) > 1 {
				slog.Warn("spoken languages stopped", "error", sidecarErr)
				return "", fmt.Errorf("Soundprint couldn't hear the audio tracks: %s", sidecarErr)
			}
			for _, t := range failedTracks {
				if err := recordFailure(t); err != nil {
					return "", err
				}
			}
			// A track sent alone that failed can't be told from a failing sidecar: its try is
			// counted (so it isn't tried for ever), and the run still stops.
			if len(failedTracks) == len(sent) {
				slog.Warn("spoken languages stopped", "error", sidecarErr)
				return "", fmt.Errorf("Soundprint couldn't hear the audio tracks: %s", sidecarErr)
			}
		}
		s.setDone(min(i+batch, len(list)))
	}
	slog.Info("spoken languages heard", "tracks", len(list), "found", found, "unclear", unclear, "unreadable", unreadable,
		"failed", failed, "took", time.Since(start).Round(time.Second))
	if firstErr != "" {
		slog.Warn("spoken languages: some tracks couldn't be heard", "first", firstErr)
	}
	if found == 0 {
		return "", nil
	}
	return fmt.Sprintf("found the language of %d audio tracks", found), nil
}

// titleLanguage returns the ISO 639-2 code of the language a track's title starts with
// ("Filipino [Original]", "Japanese 5.1", "English - Stereo"), or "".
func titleLanguage(title string) string {
	words := strings.FieldsFunc(strings.ToLower(title), func(r rune) bool { return !unicode.IsLetter(r) })
	if len(words) == 0 {
		return ""
	}
	if len(words) > 1 {
		if c, ok := languageNames[words[0]+" "+words[1]]; ok {
			return c
		}
	}
	return languageNames[words[0]]
}

var languageNames = map[string]string{
	"english": "eng", "japanese": "jpn", "french": "fre", "français": "fre", "francais": "fre", "german": "ger", "deutsch": "ger",
	"spanish": "spa", "español": "spa", "espanol": "spa", "castellano": "spa", "latino": "spa", "italian": "ita", "italiano": "ita",
	"portuguese": "por", "português": "por", "portugues": "por", "brazilian": "por", "korean": "kor", "chinese": "chi",
	"mandarin": "chi", "cantonese": "chi", "russian": "rus", "hindi": "hin", "tamil": "tam", "telugu": "tel", "malayalam": "mal",
	"kannada": "kan", "bengali": "ben", "thai": "tha", "vietnamese": "vie", "indonesian": "ind", "malay": "may",
	"filipino": "fil", "tagalog": "tgl", "turkish": "tur", "arabic": "ara", "hebrew": "heb", "persian": "per", "farsi": "per",
	"polish": "pol", "czech": "cze", "slovak": "slo", "hungarian": "hun", "romanian": "rum", "bulgarian": "bul", "greek": "gre",
	"dutch": "dut", "flemish": "dut", "swedish": "swe", "norwegian": "nor", "danish": "dan", "finnish": "fin", "icelandic": "ice",
	"ukrainian": "ukr", "serbian": "srp", "croatian": "hrv", "slovenian": "slv", "catalan": "cat", "basque": "baq",
	"galician": "glg", "urdu": "urd", "punjabi": "pan", "marathi": "mar", "gujarati": "guj",
}

// SpokenCode turns Whisper's ISO 639-1 code into the ISO 639-2 (bibliographic) code files
// use; a code it doesn't know is kept as it is.
func SpokenCode(l string) string {
	if c, ok := iso6392[l]; ok {
		return c
	}
	return l
}

var iso6392 = map[string]string{
	"af": "afr", "am": "amh", "ar": "ara", "as": "asm", "az": "aze", "ba": "bak", "be": "bel", "bg": "bul", "bn": "ben",
	"bo": "tib", "br": "bre", "bs": "bos", "ca": "cat", "cs": "cze", "cy": "wel", "da": "dan", "de": "ger", "el": "gre",
	"en": "eng", "es": "spa", "et": "est", "eu": "baq", "fa": "per", "fi": "fin", "fo": "fao", "fr": "fre", "gl": "glg",
	"gu": "guj", "ha": "hau", "haw": "haw", "he": "heb", "hi": "hin", "hr": "hrv", "ht": "hat", "hu": "hun", "hy": "arm",
	"id": "ind", "is": "ice", "it": "ita", "ja": "jpn", "jw": "jav", "ka": "geo", "kk": "kaz", "km": "khm", "kn": "kan",
	"ko": "kor", "la": "lat", "lb": "ltz", "ln": "lin", "lo": "lao", "lt": "lit", "lv": "lav", "mg": "mlg", "mi": "mao",
	"mk": "mac", "ml": "mal", "mn": "mon", "mr": "mar", "ms": "may", "mt": "mlt", "my": "bur", "ne": "nep", "nl": "dut",
	"nn": "nno", "no": "nor", "oc": "oci", "pa": "pan", "pl": "pol", "ps": "pus", "pt": "por", "ro": "rum", "ru": "rus",
	"sa": "san", "sd": "snd", "si": "sin", "sk": "slo", "sl": "slv", "sn": "sna", "so": "som", "sq": "alb", "sr": "srp",
	"su": "sun", "sv": "swe", "sw": "swa", "ta": "tam", "te": "tel", "tg": "tgk", "th": "tha", "tk": "tuk", "tl": "tgl",
	"tr": "tur", "tt": "tat", "uk": "ukr", "ur": "urd", "uz": "uzb", "vi": "vie", "yi": "yid", "yo": "yor", "yue": "chi",
	"zh": "chi",
}
