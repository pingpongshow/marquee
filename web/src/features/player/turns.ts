/**
 * One thing plays at a time in a browser, and the last one started wins: a film stops the music,
 * music stops a channel. The server allows a browser one playback session, so two players that
 * both carried on kept ending each other's: the music opened its session again and the film's
 * was gone before it could start.
 */
export type Kind = "music" | "video";

/** A player: what to do when something else is started. */
export type Player = { kind: Kind; onTaken: () => void };

/** The part of BroadcastChannel used here. */
type Channel = {
  postMessage: (message: unknown) => void;
  addEventListener: (type: "message", fn: () => void) => void;
};

export function createTurns(channel?: Channel) {
  let playing: Player | null = null;
  const listeners = new Set<() => void>();
  const set = (p: Player | null) => {
    if (playing === p) return;
    const before = playing;
    playing = p;
    listeners.forEach((l) => l());
    return before;
  };
  // Another tab of this browser started something: it's the same device to the server.
  channel?.addEventListener("message", () => set(null)?.onTaken());
  return {
    /** The person started `p`: whatever was playing stops, in the other tabs as well. */
    take(p: Player) {
      set(p)?.onTaken();
      channel?.postMessage("taken");
    },
    /** `p` has gone (closed, or its page left). Nothing starts by itself. */
    release(p: Player) {
      if (playing === p) set(null);
    },
    /** What was started last, while it's still there. */
    kind: (): Kind | null => playing?.kind ?? null,
    subscribe(fn: () => void) {
      listeners.add(fn);
      return () => {
        listeners.delete(fn);
      };
    },
  };
}

export const turns = createTurns(
  typeof BroadcastChannel === "undefined" ? undefined : new BroadcastChannel("marquee.playing"),
);
