import type { components } from "@/api/schema.gen";
import type { Entry } from "./queue";

/** Where a track's sound starts, where a crossfade out of it begins and where its sound ends (MUSIC-9). */
export type MixPoints = components["schemas"]["MixPoints"];

/** True when `b` is the next track of the album `a` is on: gapless albums are never crossfaded. */
export function continuesAlbum(a: Entry | undefined, b: Entry | undefined) {
  return (
    !!a &&
    !!b &&
    b.item.parentId === a.item.parentId &&
    (b.item.index ?? 0) === (a.item.index ?? -1) + 1
  );
}

/** The crossfade length the server is asked about: whole seconds, within what it accepts. */
export function pointsSeconds(crossfade: number) {
  return Math.min(20, Math.max(1, Math.round(crossfade)));
}

/**
 * The points, if they make sense for a track `duration` seconds long. A bad analysis must
 * not cut a track short or leave a long silence, so anything odd means "no points".
 */
export function usablePoints(p: MixPoints | null | undefined, duration: number) {
  if (!p || !isFinite(duration)) return null;
  const { startMs, mixOutMs, endMs } = p;
  const fade = endMs - mixOutMs;
  if (
    startMs >= 0 &&
    startMs < mixOutMs &&
    mixOutMs < endMs &&
    endMs <= duration * 1000 + 1000 &&
    fade >= 1000 &&
    fade <= 25_000
  )
    return p;
  return null;
}

/** Where (in seconds) the crossfade out of a track begins: its mix-out point, else its end. */
export function mixOutAt(p: MixPoints | null, duration: number) {
  return p ? Math.min(duration, p.mixOutMs / 1000) : duration;
}

/**
 * How long the crossfade out of a track should last if it should start now, else null.
 * With points it starts at the mix-out point (straight away when that has passed, after a
 * seek, unless the sound is all but over) and ends where the sound does; without them, or
 * in that last second, it fades over the track's last `crossfade` seconds as before. Very
 * short tracks are never crossfaded.
 */
export function fadeNow(
  p: MixPoints | null,
  time: number,
  duration: number,
  crossfade: number,
): number | null {
  if (!isFinite(duration) || duration <= crossfade * 2) return null;
  if (p) {
    const end = Math.min(duration, p.endMs / 1000);
    if (time < p.mixOutMs / 1000) return null;
    if (end - time > 1) return Math.max(0.5, end - time);
  }
  if (duration - time <= crossfade) return Math.max(0.5, duration - time);
  return null;
}

/** Where (in seconds) a track brought in by a crossfade should start: where its sound does. */
export function startAt(p: MixPoints | null) {
  return p && p.startMs > 0 ? p.startMs / 1000 : 0;
}
