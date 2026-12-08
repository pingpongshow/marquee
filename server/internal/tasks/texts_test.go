package tasks

import (
	"fmt"
	"strings"
	"testing"

	"marquee/internal/i18n"
)

// TestDescribe reads back the results tasks write (in the producers' own formats) in another
// language, part by part (USER-24).
func TestDescribe(t *testing.T) {
	results := []string{
		fmt.Sprintf("%d files: %d added, %d updated, %d unchanged, %d moved, %d missing, %d restored%s, %d skipped, %d failed in %s", 120, 3, 1, 110, 0, 2, 0, ", 4 removed", 1, 0, "12s"),
		fmt.Sprintf("Saved %s (%.1f MB); removed %d old backups", "marquee-20261208-183445.db", 1.2, 0),
		"Frame timing of 3 checked, 1 out of order; 2 couldn't be read (tried again next time)",
		fmt.Sprintf("%d checked, %d damaged; frame timing of %d checked, %d out of order", 40, 1, 40, 0),
		fmt.Sprintf("Checked %d seasons and movies in %s: found %d intros and %d credits; %d left for the next maintenance window", 9, "4m2s", 7, 8, 30),
		fmt.Sprintf("Checked %d recordings: found and removed %d commercial breaks; %d failed; %d being watched, left for next time; %d left for next time", 4, 12, 1, 1, 2),
		fmt.Sprintf("Made %d thumbnails (%d files couldn't be read); %d left for next time", 50, 2, 9),
		fmt.Sprintf("Made previews for %d videos in %s (%d failed)", 6, "3m0s", 1),
		fmt.Sprintf("%d from tags, %d measured, %d unreadable", 900, 40, 2),
		fmt.Sprintf("Found the language of %d of %d subtitle tracks", 3, 4),
		fmt.Sprintf("Fetched %d; every VOD title has its suggestion data", 12),
		fmt.Sprintf("Fetched %d; %d left for the next run", 12, 30),
		fmt.Sprintf("Looked up %d anime (%d found on AniList)", 5, 4),
		fmt.Sprintf("Looked up %d of %d artists and albums (%d found); continuing next time", 50, 90, 41),
		fmt.Sprintf("Checked %d movies; %d collections", 300, 12),
		"Looked up 12 artists' similar artists (ListenBrainz); 12 artists' tags (ListenBrainz); 40 tracks' tags (ListenBrainz); 12 artists on Last.fm; 40 tracks' tags (Last.fm)",
		fmt.Sprintf("Stopped after %d of %d tracks (%d with lyrics); continues next run", 10, 40, 3),
		fmt.Sprintf("Looked up %d artists; %d left for later", 20, 5),
		fmt.Sprintf("Looked up %d tracks, found lyrics for %d", 40, 12),
		fmt.Sprintf("Indexed the lyrics of %d tracks in %s", 80, "1m4s"),
		fmt.Sprintf("Analysed %d tracks in %s (%d unreadable); measured what %d tracks are like; read the language of %d tracks' lyrics; found the language of %d audio tracks; tried the %s sound model on %d tracks", 30, "2m0s", 1, 30, 4, 2, "clap", 30),
		fmt.Sprintf("%d tracks paired with the tracks played or kept with them (%d listening sessions)", 400, 25),
		"Soundprint analysis isn't running: connection refused",
		"interrupted by server restart",
	}
	ctx := i18n.For("de")
	for _, r := range results {
		got := Describe(ctx, r)
		for _, english := range []string{"added", "Saved", "removed", "checked", "found", "left for", "failed", "Made", "Looked up", "tracks", "Fetched", "Indexed", "Analysed", "measured", "language", "interrupted"} {
			if strings.Contains(got, english) {
				t.Errorf("%q\n  became %q, which still has %q", r, got, english)
				break
			}
		}
	}
	if got := Describe(i18n.For("en"), results[0]); got != results[0] {
		t.Errorf("English changed: %q", got)
	}
}
