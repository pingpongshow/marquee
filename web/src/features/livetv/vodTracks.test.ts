import { describe, expect, it } from "vitest";
import { renditionIndex, subtitleLabel, subtitleNeedsSession, textSubtitles, type VodTrack } from "./vodTracks";

const sub = (index: number, image?: boolean): VodTrack => ({ index, image, codec: "x", default: false, forced: false, hearingImpaired: false });
const tracks = [sub(3), sub(4, true), sub(6)];

describe("vod tracks", () => {
  it("knows a rendition by its address", () => {
    expect(renditionIndex("http://h/api/v1/stream/ab/subtitles/12.m3u8")).toBe(12);
    expect(renditionIndex("https://cdn.example/subs/en.m3u8")).toBe(-1);
  });
  it("starts a new session only when an image subtitle comes or goes", () => {
    expect(subtitleNeedsSession(tracks, 3, 6)).toBe(false);
    expect(subtitleNeedsSession(tracks, 3, -1)).toBe(false);
    expect(subtitleNeedsSession(tracks, 3, 4)).toBe(true);
    expect(subtitleNeedsSession(tracks, 4, -1)).toBe(true);
  });
  it("names a subtitle without its format, and says Forced once", () => {
    expect(subtitleLabel({ ...sub(1), language: "eng", title: "Forced", forced: true })).toBe("English · Forced");
    expect(subtitleLabel({ ...sub(1, true), language: "spa", hearingImpaired: true })).toBe("Spanish · SDH");
    expect(subtitleLabel(sub(1))).toBe("");
  });
  it("lists text subtitles as the stream does", () => {
    expect(textSubtitles(tracks).map((s) => s.index)).toEqual([3, 6]);
  });
});
