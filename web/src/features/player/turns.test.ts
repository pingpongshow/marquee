import { describe, expect, it, vi } from "vitest";
import { createTurns, type Kind, type Player } from "./turns";

const player = (kind: Kind) => ({ kind, onTaken: vi.fn() }) satisfies Player;

/** Browser tabs sharing a channel: a message reaches every tab but its sender. */
function tabs(n: number) {
  const listeners: (() => void)[] = [];
  return Array.from({ length: n }, (_, i) =>
    createTurns({
      postMessage: () => listeners.forEach((l, j) => j !== i && l()),
      addEventListener: (_type, fn) => {
        listeners[i] = fn;
      },
    }),
  );
}

describe("turns", () => {
  it("a film stops the music, and music stops the film", () => {
    const t = createTurns();
    const music = player("music");
    const film = player("video");
    t.take(music);
    t.take(film);
    expect(music.onTaken).toHaveBeenCalledTimes(1);
    expect(film.onTaken).not.toHaveBeenCalled();
    expect(t.kind()).toBe("video");
    t.take(music);
    expect(film.onTaken).toHaveBeenCalledTimes(1);
    expect(music.onTaken).toHaveBeenCalledTimes(1);
    expect(t.kind()).toBe("music");
  });

  it("playing again what's already playing stops nothing", () => {
    const t = createTurns();
    const music = player("music");
    t.take(music);
    t.take(music);
    expect(music.onTaken).not.toHaveBeenCalled();
  });

  it("closing the film starts nothing, and stops nothing later", () => {
    const t = createTurns();
    const music = player("music");
    const film = player("video");
    t.take(music);
    t.take(film);
    t.release(film);
    expect(t.kind()).toBeNull();
    t.take(music);
    expect(film.onTaken).not.toHaveBeenCalled();
  });

  it("a player already stopped can't end another's turn by closing", () => {
    const t = createTurns();
    const film = player("video");
    const music = player("music");
    t.take(film);
    t.take(music);
    t.release(film);
    expect(t.kind()).toBe("music");
  });

  it("stops what plays in another tab, once", () => {
    const [a, b] = tabs(2) as [ReturnType<typeof createTurns>, ReturnType<typeof createTurns>];
    const music = player("music");
    const film = player("video");
    a.take(music);
    b.take(film);
    expect(music.onTaken).toHaveBeenCalledTimes(1);
    expect(film.onTaken).not.toHaveBeenCalled();
    expect(a.kind()).toBeNull();
    b.take(film);
    expect(music.onTaken).toHaveBeenCalledTimes(1);
  });

  it("tells who listens when it changes, before the one stopped hears of it", () => {
    const t = createTurns();
    const seen: (Kind | null)[] = [];
    const off = t.subscribe(() => seen.push(t.kind()));
    const music = player("music");
    music.onTaken.mockImplementation(() => expect(t.kind()).toBe("video"));
    t.take(music);
    t.take(player("video"));
    off();
    t.take(player("music"));
    expect(seen).toEqual(["music", "video"]);
  });
});
