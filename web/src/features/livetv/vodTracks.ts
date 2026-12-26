import type { components } from "@/api/schema.gen";
import { trackLanguage } from "@/features/browse/format";
import { t } from "@/i18n";

// Which audio and subtitles a film or episode on demand plays (PLAY-8). A file the server
// makes into a stream lists its tracks with the session: the stream has one audio track and
// every text subtitle, so another audio track, or an image subtitle (drawn into the picture),
// takes a new session. A stream passed through from its source has whatever the source put in.

export type VodSession = components["schemas"]["VodSession"];
export type VodTrack = components["schemas"]["VodTrack"];

/** What to start with: a track chosen in the player, and where it was. */
export type VodPick = { audioIndex?: number; subtitleIndex?: number; startMs?: number };

/** The file's subtitle index of a rendition in the server's stream, from its playlist's address. */
export function renditionIndex(url: string): number {
  const m = /\/subtitles\/(\d+)\.m3u8(?:$|[?#])/.exec(url);
  return m ? Number(m[1]) : -1;
}

/** Whether going from one subtitle to another (−1 = off) changes the picture itself. */
export function subtitleNeedsSession(tracks: VodTrack[], from: number, to: number): boolean {
  return tracks.some((s) => !!s.image && (s.index === from || s.index === to));
}

/** What a subtitle is listed as: language, title, and Forced or SDH unless the title says so. */
export function subtitleLabel(s: VodTrack): string {
  const title = s.title?.trim() ?? "";
  const says = (word: string) => title.toLowerCase().includes(word);
  return [
    s.language ? trackLanguage(s) : "",
    title,
    s.forced && !says("forced") ? t("Forced") : "",
    s.hearingImpaired && !says("sdh") ? t("SDH") : "",
  ]
    .filter(Boolean)
    .join(" · ");
}

/** The text subtitles in the order the stream lists them. */
export function textSubtitles(tracks: VodTrack[]): VodTrack[] {
  return tracks.filter((s) => !s.image);
}
