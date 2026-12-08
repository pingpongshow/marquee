package tasks

import (
	"context"
	"strings"

	"marquee/internal/encode"
	"marquee/internal/i18n"
)

// texts are the English results scheduled tasks keep in the database (a run's message), for
// Describe to show in each person's language (USER-24). A result's parts between "; " are
// matched one at a time, and a value is matched again ("Looked up {things}"). More specific
// texts come first: a text that starts with a value matches a lot.
var texts = []string{
	// Library scans.
	i18n.K("{found} files: {added} added, {updated} updated, {unchanged} unchanged, {moved} moved, {missing} missing, {restored} restored, {removed} removed, {skipped} skipped, {failed} failed in {time}"),
	i18n.K("{found} files: {added} added, {updated} updated, {unchanged} unchanged, {moved} moved, {missing} missing, {restored} restored, {skipped} skipped, {failed} failed in {time}"),
	// Backups.
	i18n.K("Saved {name} ({size} MB)"),
	i18n.K("removed {count} old backups"),
	// File checks.
	i18n.K("{checked} checked, {damaged} damaged"),
	i18n.K("Frame timing of {count} checked, {wrong} out of order"),
	i18n.K("frame timing of {count} checked, {wrong} out of order"),
	i18n.K("{count} couldn't be read (tried again next time)"),
	// Intros and credits, commercials, thumbnails and previews.
	i18n.K("Checked {count} seasons and movies in {time}: found {intros} intros and {credits} credits"),
	i18n.K("Checked {count} recordings: found and removed {breaks} commercial breaks"),
	i18n.K("Checked {count} recordings: found {breaks} commercial breaks"),
	i18n.K("{count} being watched, left for next time"),
	i18n.K("Made {count} thumbnails ({failed} files couldn't be read)"),
	i18n.K("Made {count} thumbnails"),
	i18n.K("Made previews for {count} videos in {time} ({failed} failed)"),
	i18n.K("Made previews for {count} videos in {time}"),
	i18n.K("{count} left for the next maintenance window"),
	i18n.K("{count} left for next time"),
	i18n.K("{count} left for the next run"),
	i18n.K("{count} failed"),
	// Loudness, subtitles, VOD.
	i18n.K("{tags} from tags, {measured} measured, {failed} unreadable"),
	i18n.K("Found the language of {found} of {total} subtitle tracks"),
	i18n.K("Fetched {count}"),
	i18n.K("every VOD title has its suggestion data"),
	// Metadata.
	i18n.K("Looked up {count} anime ({found} found on AniList)"),
	i18n.K("Looked up {checked} of {total} artists and albums ({found} found)"),
	i18n.K("continuing next time"),
	i18n.K("Looked up {count} artists and albums ({found} found)"),
	i18n.K("Looked up {checked} of {total} ({found} found)"),
	i18n.K("stopped: {error}"),
	i18n.K("Checked {count} movies"),
	i18n.K("{count} collections"),
	// Lyrics.
	i18n.K("Stopped after {count} of {total} tracks ({found} with lyrics)"),
	i18n.K("continues next run"),
	i18n.K("Looked up {count} tracks, found lyrics for {found}"),
	// In Town.
	i18n.K("Removed {count} past shows"),
	i18n.K("Looked up {count} artists, then stopped: {error}"),
	i18n.K("{count} left for later"),
	i18n.K("Looked up {count} artists"),
	// Muse and recommendations.
	i18n.K("All {count} movies and shows are indexed"),
	i18n.K("Indexed {count} movies and shows in {time}"),
	i18n.K("All {count} tracks with lyrics are indexed"),
	i18n.K("Indexed the lyrics of {count} tracks in {time}"),
	i18n.K("All {count} artists and albums are indexed"),
	i18n.K("Indexed {count} artists and albums in {time}"),
	i18n.K("Stopped (AI turned off) after {count}"),
	// Soundprint.
	i18n.K("Soundprint analysis isn't running: {error}"),
	i18n.K("{count} tracks paired with the tracks played or kept with them ({sessions} listening sessions)"),
	i18n.K("All {count} tracks analysed"),
	i18n.K("Stopped (turned off) after {count} tracks"),
	i18n.K("Analysed {count} tracks in {time} ({failed} unreadable)"),
	i18n.K("Analysed {count} tracks in {time}"),
	i18n.K("measured what {count} tracks are like"),
	i18n.K("read the language of {count} tracks' lyrics"),
	i18n.K("found the language of {count} audio tracks"),
	i18n.K("tried the {model} sound model on the library: it's ready to compare"),
	i18n.K("tried the {model} sound model on {count} tracks"),
	// Similar artists and tags ("Looked up 12 artists on Last.fm; 40 tracks' tags (Last.fm)")
	// last: "Looked up {things}" matches any "Looked up".
	i18n.K("Looked up {things}"),
	i18n.K("{count} artists' similar artists (ListenBrainz)"),
	i18n.K("{count} artists' tags (ListenBrainz)"),
	i18n.K("{count} tracks' tags (ListenBrainz)"),
	i18n.K("{count} artists on Last.fm"),
	i18n.K("{count} tracks' tags (Last.fm)"),
}

// Describe is a task run's result, kept in English, in ctx's language.
func Describe(ctx context.Context, s string) string {
	parts := strings.Split(s, "; ")
	for i, p := range parts {
		parts[i] = encode.Reword(ctx, p, texts)
	}
	return strings.Join(parts, "; ")
}
