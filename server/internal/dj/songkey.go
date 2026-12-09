package dj

import (
	"strings"
	"unicode"

	"golang.org/x/text/unicode/norm"
)

// songKey is which song a track is, so a set isn't offered the same song again from another
// file: a remaster, the album and the single, a compilation's copy (DJ-11). The title loses its
// version labels ("2015 Remaster", "Radio Edit", "12 Inch Version", "Original Mix", "Live", a
// featured artist) and the artist is the first one credited; remixes and parts stay apart. An
// artist of "Various Artists" (or none) is empty: such a track matches on its title alone. The
// DJ app uses the same rules (SongKey.swift).
type songKey struct{ title, artist string }

var (
	songDistinct = []string{"remix", "rmx", "rework", "bootleg", "vip", "flip", "part", "pt.", "pt ", "mashup", "reprise"}
	songVersion  = []string{"remaster", "version", "edit", "mix", "live", "mono", "stereo", "single", "radio", "extended",
		"original", "bonus", "explicit", "clean", "deluxe", "album", "soundtrack", "feat", "ft.",
		"instrumental", "acoustic", "demo", "anniversary", "session"}
	variousArtists = map[string]bool{"variousartists": true, "various": true, "va": true, "unknownartist": true, "unknown": true, "": true}
)

func newSongKey(title, artist string) songKey {
	return songKey{title: normalTitle(title), artist: normalArtist(artist)}
}

// foldText lowercases and drops accents (é → e) and curly apostrophes.
func foldText(s string) string {
	var b strings.Builder
	for _, r := range norm.NFKD.String(s) {
		if unicode.Is(unicode.Mn, r) {
			continue
		}
		if r == '’' {
			r = '\''
		}
		b.WriteRune(unicode.ToLower(r))
	}
	return b.String()
}

func lettersOnly(s string) string {
	var b strings.Builder
	for _, r := range s {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			b.WriteRune(r)
		}
	}
	return b.String()
}

func containsAny(s string, words []string) bool {
	for _, w := range words {
		if strings.Contains(s, w) {
			return true
		}
	}
	return false
}

func normalTitle(raw string) string {
	s := foldText(raw)
	// Bracketed labels: "(2015 Remaster)", "[Live]", "(feat. X)"… but not "(X Remix)" or "(Part 2)".
	for changed := true; changed; {
		changed = false
		for _, p := range [][2]string{{"(", ")"}, {"[", "]"}, {"{", "}"}} {
			a := strings.LastIndex(s, p[0])
			if a < 0 {
				continue
			}
			b := strings.Index(s[a+1:], p[1])
			if b < 0 {
				continue
			}
			b += a + 1
			inner := s[a+1 : b]
			repl := " "
			if containsAny(inner, songDistinct) {
				repl = " \x01" + inner + "\x02 " // kept, and not looked at again
			}
			s = s[:a] + repl + s[b+1:]
			changed = true
		}
	}
	// " - 2009 Remaster", " – Radio Edit", " - Live at…"
	for _, dash := range []string{" - ", " – ", " — "} {
		if i := strings.Index(s, dash); i >= 0 {
			tail := s[i+len(dash):]
			numeric := strings.TrimSpace(tail) != "" && strings.IndexFunc(strings.TrimSpace(tail), func(r rune) bool { return !unicode.IsDigit(r) }) < 0
			if !containsAny(tail, songDistinct) && (containsAny(tail, songVersion) || numeric) {
				s = s[:i]
			}
		}
	}
	// "Title feat. X" without brackets.
	for _, f := range []string{" feat. ", " feat ", " ft. ", " featuring "} {
		if i := strings.Index(s, f); i >= 0 {
			s = s[:i]
		}
	}
	if k := lettersOnly(s); k != "" {
		return k
	}
	return lettersOnly(foldText(raw))
}

func normalArtist(raw string) string {
	s := " " + foldText(raw) + " "
	for _, sep := range []string{" feat. ", " feat ", " ft. ", " featuring ", " with ", " & ", " and ", ", ", " x ", " vs. ", " vs ", "; ", " / "} {
		if i := strings.Index(s, sep); i >= 0 {
			s = s[:i] + " "
		}
	}
	s = strings.TrimSpace(s)
	s = strings.TrimPrefix(s, "the ")
	k := lettersOnly(s)
	if variousArtists[k] {
		return ""
	}
	return k
}

// songSet is the songs a set has had.
type songSet struct {
	keys          map[songKey]bool
	titles        map[string]bool // every song's title
	unknownTitles map[string]bool // titles of songs with no known artist
}

func newSongSet() *songSet {
	return &songSet{keys: map[songKey]bool{}, titles: map[string]bool{}, unknownTitles: map[string]bool{}}
}

func (s *songSet) add(k songKey) {
	s.keys[k] = true
	s.titles[k.title] = true
	if k.artist == "" {
		s.unknownTitles[k.title] = true
	}
}

func (s *songSet) has(k songKey) bool {
	if s.keys[k] {
		return true
	}
	if k.artist == "" {
		return s.titles[k.title]
	}
	return s.unknownTitles[k.title]
}
