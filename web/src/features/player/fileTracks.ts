/**
 * Which of a file's own tracks play when the browser plays the file itself (PLAY-8). Safari
 * chooses by itself: the audio in the computer's language, and, once it has read the file's
 * built-in subtitles, one of those in place of Marquee's. So the tracks asked for are set here,
 * and set again whenever Safari changes them. Streams repackaged by the server carry only the
 * chosen audio and no built-in subtitles.
 */

type AudioTrackLike = { enabled: boolean; language?: string };
type AudioTracks = EventTarget & ArrayLike<AudioTrackLike>;
type Video = HTMLVideoElement & { audioTracks?: AudioTracks; webkitDisplayingFullscreen?: boolean };

/** Whether this browser lets a page choose a file's audio track (Safari does; Chrome and Firefox don't). */
export function canSwitchAudio(): boolean {
  return typeof HTMLMediaElement !== "undefined" && "audioTracks" in HTMLMediaElement.prototype;
}

/** "jpn", "ja" and "ja-JP" are one language. */
function language(code?: string) {
  if (!code) return "";
  try {
    return (Intl.getCanonicalLocales(code)[0] ?? "").split("-")[0];
  } catch {
    return "";
  }
}

/**
 * The browser's audio track for a stream of the file: the one in the same place, or if the
 * browser lists fewer (it can't play them all), the only one in its language. −1: can't tell.
 */
export function audioIndex(
  tracks: ArrayLike<{ language?: string }>,
  streams: { id: number; language?: string }[],
  streamId?: number,
): number {
  const at = streams.findIndex((s) => s.id === streamId);
  if (at < 0) return -1;
  if (tracks.length === streams.length) return at;
  const want = language(streams[at]?.language);
  if (!want || want === "und") return -1;
  const same = Array.from(tracks, (t, i) => (language(t.language) === want ? i : -1)).filter((i) => i >= 0);
  return same.length === 1 ? (same[0] ?? -1) : -1;
}

/** Safari's own choices come within this long of a file's tracks appearing. */
const SETTLE_MS = 2000;

export type FollowOptions = {
  /** The browser plays the file itself. */
  file: boolean;
  /** The file's audio streams in order, and the one to play. */
  audio: () => { streams: { id: number; language?: string }[]; want?: number };
  /** Marquee's own subtitle track, when there is one (styled subtitles are drawn without). */
  ownTrack: () => TextTrack | null;
  /** The stream Marquee's own track shows. */
  subtitleId?: number;
  /** The file's built-in subtitle streams that the browser may list, in order. */
  builtIn: () => number[];
  /** The viewer chose a subtitle stream in the system's player, or turned them off (−1). */
  onSubtitle: (id: number) => void;
};

/**
 * Keeps the chosen tracks on, until the returned function is called. A subtitle change counts
 * as the viewer's only in the system's own player (an iPhone's full screen, which has a
 * subtitle menu), and stays after it closes. Anywhere else it's the browser's, and is undone.
 */
export function followTracks(video: HTMLVideoElement, o: FollowOptions): () => void {
  const v = video as Video;
  let own = o.ownTrack();
  let shown: TextTrack | null = own;
  let settledAt = performance.now() + SETTLE_MS;
  let last = own ? (o.subtitleId ?? -1) : -1;

  const setAudio = () => {
    if (!o.file || !v.audioTracks) return;
    const { streams, want } = o.audio();
    const at = audioIndex(v.audioTracks, streams, want);
    if (at < 0) return;
    Array.from(v.audioTracks).forEach((t, i) => {
      if (t.enabled !== (i === at)) t.enabled = i === at;
    });
  };
  const setText = () => {
    // Re-timed subtitles come as a new track, which shows.
    const now = o.ownTrack();
    if (now !== own) {
      own = now;
      shown = now;
    }
    if (!o.file) return;
    for (const t of Array.from(v.textTracks)) {
      const mode = t === shown ? "showing" : "disabled";
      if (t.mode !== mode) t.mode = mode;
    }
  };
  const onTextChange = () => {
    if (!v.webkitDisplayingFullscreen || performance.now() < settledAt) {
      setText();
      return;
    }
    const tracks = Array.from(v.textTracks);
    shown = tracks.find((t) => t.mode === "showing") ?? null;
    let id: number | undefined = -1;
    if (shown && shown === own) id = o.subtitleId;
    else if (shown) {
      // Safari lists each of the file's subtitles twice (the second for forced lines only).
      const builtIn = o.builtIn();
      const listed = tracks.filter((t) => t !== own);
      const each = listed.length / builtIn.length;
      id = Number.isInteger(each) ? builtIn[Math.floor(listed.indexOf(shown) / each)] : undefined;
    }
    if (id === undefined || id === last) return;
    last = id;
    o.onSubtitle(id);
  };
  const onTracks = () => {
    settledAt = performance.now() + SETTLE_MS;
    setAudio();
    setText();
  };
  const audioTracks = v.audioTracks;
  onTracks();
  v.addEventListener("loadedmetadata", onTracks);
  v.textTracks.addEventListener("addtrack", onTracks);
  v.textTracks.addEventListener("change", onTextChange);
  audioTracks?.addEventListener("addtrack", onTracks);
  return () => {
    v.removeEventListener("loadedmetadata", onTracks);
    v.textTracks.removeEventListener("addtrack", onTracks);
    v.textTracks.removeEventListener("change", onTextChange);
    audioTracks?.removeEventListener("addtrack", onTracks);
  };
}
