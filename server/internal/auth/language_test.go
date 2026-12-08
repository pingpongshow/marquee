package auth

import "testing"

func TestLanguageSetsAudioAndSubtitles(t *testing.T) {
	prev := Preferences{AudioLanguage: "eng", SubtitleLanguage: "eng"}

	// Choosing German makes German the audio and subtitle language.
	p := prev
	p.Language = "de"
	p.FollowLanguage(prev)
	if p.AudioLanguage != "ger" || p.SubtitleLanguage != "ger" {
		t.Fatalf("got audio %q subtitles %q, want ger", p.AudioLanguage, p.SubtitleLanguage)
	}

	// Audio changed in the same update stays as chosen.
	p = Preferences{Language: "ja", AudioLanguage: "jpn", SubtitleLanguage: "eng"}
	p.FollowLanguage(Preferences{Language: "de", AudioLanguage: "ger", SubtitleLanguage: "eng"})
	if p.AudioLanguage != "jpn" || p.SubtitleLanguage != "jpn" {
		t.Fatalf("changed tracks were overridden: %q %q", p.AudioLanguage, p.SubtitleLanguage)
	}

	// The same language again changes nothing, and nor does the device's language.
	p = Preferences{Language: "de", AudioLanguage: "jpn"}
	p.FollowLanguage(Preferences{Language: "de", AudioLanguage: "jpn"})
	if p.AudioLanguage != "jpn" {
		t.Fatal("re-saving the language changed the audio language")
	}
	p = Preferences{AudioLanguage: "eng"}
	p.FollowLanguage(Preferences{Language: "fr", AudioLanguage: "eng"})
	if p.AudioLanguage != "eng" {
		t.Fatal("going back to the device's language changed the audio language")
	}

	// With no audio or subtitle language of their own, the app language's is used.
	p = Preferences{Language: "pt-BR"}
	if p.AudioLang() != "por" || p.SubtitleLang() != "por" {
		t.Fatalf("got %q %q", p.AudioLang(), p.SubtitleLang())
	}
	if (Preferences{Language: "pt-BR", AudioLanguage: "eng"}).AudioLang() != "eng" {
		t.Fatal("a chosen audio language should win")
	}
}
