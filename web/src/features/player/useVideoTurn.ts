import { useCallback, useEffect, useMemo, useRef, type RefObject } from "react";
import { turns, type Player } from "./turns";

/**
 * A video's place in "the last one started wins" (see turns.ts). It takes over when it opens,
 * before its stream is asked for, and stops when something else is started. Played again after
 * that, it takes over once more.
 *
 * `silent`: a muted preview, which disturbs nothing and is left alone.
 * `onTaken`: instead of pausing (a preview goes back to being muted).
 * `onReturn`: it's played again after being stopped, when its session may be gone.
 *
 * Call it before the effect that starts the stream, and start the video with `start`.
 */
export function useVideoTurn(
  video: RefObject<HTMLVideoElement | null>,
  opts: { silent?: boolean; onTaken?: () => void; onReturn?: () => void } = {},
) {
  const { silent = false } = opts;
  const latest = useRef(opts);
  useEffect(() => {
    latest.current = opts;
  });
  /** Something else was started since: nothing here may start by itself. */
  const stopped = useRef(false);
  const element = useRef<HTMLVideoElement | null>(null);
  const player = useMemo<Player>(
    () => ({
      kind: "video",
      onTaken: () => {
        if (latest.current.onTaken) return latest.current.onTaken();
        stopped.current = true;
        const v = element.current;
        if (!v) return;
        v.autoplay = false; // one still loading mustn't start when it's ready
        v.pause();
      },
    }),
    [],
  );

  /** The person plays this one: it takes over again. */
  const take = useCallback(() => {
    const back = stopped.current;
    stopped.current = false;
    turns.take(player);
    if (back) latest.current.onReturn?.();
  }, [player]);

  /** Starts the video, unless something else was started while it was loading. */
  const start = useCallback(
    (v: HTMLVideoElement): Promise<void> => (stopped.current ? Promise.resolve() : v.play()),
    [],
  );

  useEffect(() => {
    if (silent) return;
    const v = video.current;
    element.current = v;
    stopped.current = false;
    turns.take(player);
    const onPlay = () => stopped.current && take();
    v?.addEventListener("play", onPlay);
    return () => {
      v?.removeEventListener("play", onPlay);
      turns.release(player);
    };
  }, [silent, player, take, video]);

  const isStopped = useCallback(() => stopped.current, []);
  return useMemo(() => ({ take, start, isStopped }), [take, start, isStopped]);
}
