import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { audioIndex, followTracks, type FollowOptions } from "./fileTracks";

class List<T> extends EventTarget {
  [i: number]: T;
  length = 0;
  push(t: T) {
    this[this.length++] = t;
    this.dispatchEvent(new Event("addtrack"));
  }
}
type Text = { name: string; mode: string };
class FakeVideo extends EventTarget {
  audioTracks: List<{ enabled: boolean; language: string }> | undefined = new List();
  textTracks = new List<Text>();
  webkitDisplayingFullscreen = false;
}
const streams = [
  { id: 11, language: "jpn" },
  { id: 12, language: "eng" },
];

describe("audioIndex", () => {
  it("matches by place, whatever the languages say", () => {
    expect(audioIndex([{ language: "" }, { language: "en" }], streams, 11)).toBe(0);
    expect(audioIndex([{ language: "" }, { language: "en" }], streams, 12)).toBe(1);
  });
  it("matches by language when the browser lists fewer, and not when it can't tell", () => {
    const three = [...streams, { id: 13, language: "eng" }];
    expect(audioIndex([{ language: "ja" }, { language: "en-US" }], three, 11)).toBe(0);
    expect(audioIndex([{ language: "en" }, { language: "en" }], three, 13)).toBe(-1);
    expect(audioIndex([{ language: "en" }], [{ id: 1 }, { id: 2 }], 1)).toBe(-1);
    expect(audioIndex([{ language: "en" }], streams, undefined)).toBe(-1);
  });
});

describe("followTracks", () => {
  let v: FakeVideo, own: Text | null, chosen: number[];
  beforeEach(() => {
    vi.useFakeTimers({ toFake: ["performance"] });
    v = new FakeVideo();
    own = { name: "own", mode: "showing" };
    v.textTracks.push(own);
    chosen = [];
  });
  afterEach(() => void vi.useRealTimers());
  const follow = (o: Partial<FollowOptions> = {}) =>
    followTracks(v as unknown as HTMLVideoElement, {
      file: true,
      audio: () => ({ streams, want: 11 }),
      ownTrack: () => own as unknown as TextTrack | null,
      subtitleId: 21,
      builtIn: () => [20, 21],
      onSubtitle: (id) => chosen.push(id),
      ...o,
    });
  /** Safari reads the file: the English audio on, its own English subtitles in place of ours. */
  const load = () => {
    v.audioTracks?.push({ enabled: false, language: "ja" });
    v.audioTracks?.push({ enabled: true, language: "en" });
    v.textTracks.push({ name: "jpn", mode: "disabled" });
    v.textTracks.push({ name: "eng", mode: "disabled" });
    v.dispatchEvent(new Event("loadedmetadata"));
    show("eng");
  };
  const show = (name: string | null) => {
    for (const t of Array.from(v.textTracks)) t.mode = t.name === name ? "showing" : "disabled";
    v.textTracks.dispatchEvent(new Event("change"));
  };
  const showing = () => Array.from(v.textTracks).filter((t) => t.mode === "showing").map((t) => t.name);
  const audio = () => Array.from(v.audioTracks!).map((t) => t.enabled);

  it("plays the chosen audio and Marquee's subtitles, and reports nothing", () => {
    follow();
    load();
    expect(audio()).toEqual([true, false]);
    expect(showing()).toEqual(["own"]);
    vi.advanceTimersByTime(60_000);
    show("eng");
    expect(showing()).toEqual(["own"]);
    expect(chosen).toEqual([]);
  });

  it("keeps the built-in subtitles off when subtitles are off", () => {
    own = null;
    v.textTracks = new List();
    follow({ subtitleId: undefined });
    load();
    expect(showing()).toEqual([]);
    expect(chosen).toEqual([]);
  });

  it("keeps and reports what's chosen in the system's full-screen player", () => {
    follow();
    load();
    vi.advanceTimersByTime(60_000);
    v.webkitDisplayingFullscreen = true;
    show(null);
    expect(chosen).toEqual([-1]);
    v.webkitDisplayingFullscreen = false;
    show("eng"); // Safari's own doing again
    expect(showing()).toEqual([]);
    v.webkitDisplayingFullscreen = true;
    show("own");
    show("jpn");
    v.webkitDisplayingFullscreen = false;
    v.textTracks.dispatchEvent(new Event("change"));
    expect(showing()).toEqual(["jpn"]);
    expect(chosen).toEqual([-1, 21, 20]);
  });

  it("knows which of the file's subtitles was chosen when Safari lists each twice", () => {
    follow();
    load();
    v.textTracks = Object.assign(v.textTracks, { length: 1 });
    for (const name of ["jpn", "jpn forced", "eng", "eng forced"]) v.textTracks.push({ name, mode: "disabled" });
    vi.advanceTimersByTime(60_000);
    v.webkitDisplayingFullscreen = true;
    show("jpn");
    show("eng");
    expect(chosen).toEqual([20, 21]);
  });

  it("doesn't take Safari's switch for a choice when a file loads in full screen", () => {
    v.webkitDisplayingFullscreen = true;
    follow();
    load();
    expect(showing()).toEqual(["own"]);
    expect(chosen).toEqual([]);
  });

  it("leaves an audio choice alone when subtitles change", () => {
    follow();
    load();
    v.audioTracks![0]!.enabled = false;
    v.audioTracks![1]!.enabled = true;
    show("eng");
    expect(audio()).toEqual([false, true]);
  });

  it("shows re-timed subtitles, which come as a new track", () => {
    follow();
    load();
    own = { name: "shifted", mode: "disabled" };
    v.textTracks.push(own);
    expect(showing()).toEqual(["shifted"]);
  });

  it("leaves repackaged streams and browsers without audio tracks alone", () => {
    follow({ file: false });
    load();
    expect(audio()).toEqual([false, true]);
    expect(showing()).toEqual(["eng"]);
    expect(chosen).toEqual([]);
    v.audioTracks = undefined;
    follow()();
  });
});
