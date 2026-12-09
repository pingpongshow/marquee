import { describe, expect, it } from "vitest";
import type { ItemSummary } from "@/api/types";
import {
  continuesAlbum,
  fadeNow,
  mixOutAt,
  pointsSeconds,
  startAt,
  usablePoints,
  type MixPoints,
} from "./mixPoints";
import type { Entry } from "./queue";

const pts = (startMs: number, mixOutMs: number, endMs: number): MixPoints => ({
  id: 1,
  startMs,
  mixOutMs,
  endMs,
});
const entry = (key: number, parentId?: number, index?: number): Entry => ({
  key,
  item: { id: key, parentId, index } as unknown as ItemSummary,
});

describe("usablePoints", () => {
  it("keeps sensible points", () => {
    const p = pts(800, 200_000, 208_000);
    expect(usablePoints(p, 215)).toBe(p);
    // The sound may end up to a second past the reported duration.
    expect(usablePoints(pts(0, 200_000, 215_900), 215)).not.toBeNull();
  });

  it("drops points out of order, past the end, or with an odd fade length", () => {
    expect(usablePoints(pts(-1, 200_000, 208_000), 215)).toBeNull();
    expect(usablePoints(pts(200_000, 200_000, 208_000), 215)).toBeNull();
    expect(usablePoints(pts(0, 208_000, 208_000), 215)).toBeNull();
    expect(usablePoints(pts(0, 200_000, 216_500), 215)).toBeNull();
    expect(usablePoints(pts(0, 200_000, 200_500), 215)).toBeNull();
    expect(usablePoints(pts(0, 100_000, 130_000), 215)).toBeNull();
  });

  it("needs points and a known duration", () => {
    expect(usablePoints(null, 215)).toBeNull();
    expect(usablePoints(undefined, 215)).toBeNull();
    expect(usablePoints(pts(0, 200_000, 208_000), NaN)).toBeNull();
  });
});

describe("fadeNow", () => {
  const p = pts(0, 180_000, 190_000); // a 200 s track with a 10 s quiet tail

  it("waits for the mix-out point, then fades to where the sound ends", () => {
    expect(fadeNow(p, 179, 200, 6)).toBeNull();
    expect(fadeNow(p, 180, 200, 6)).toBeCloseTo(10);
  });

  it("starts at once after a seek past the mix-out point", () => {
    expect(fadeNow(p, 185, 200, 6)).toBeCloseTo(5);
  });

  it("falls back to the last seconds when the sound is all but over", () => {
    expect(fadeNow(p, 189.5, 200, 6)).toBeNull();
    expect(fadeNow(p, 195, 200, 6)).toBeCloseTo(5);
  });

  it("without points fades over the last seconds, as before", () => {
    expect(fadeNow(null, 193, 200, 6)).toBeNull();
    expect(fadeNow(null, 194, 200, 6)).toBeCloseTo(6);
    expect(fadeNow(null, 199.9, 200, 6)).toBeCloseTo(0.5);
  });

  it("never crossfades very short tracks", () => {
    expect(fadeNow(null, 9, 12, 6)).toBeNull();
    expect(fadeNow(pts(0, 5_000, 10_000), 6, 12, 6)).toBeNull();
  });
});

describe("helpers", () => {
  it("preloads ahead of the mix-out point", () => {
    expect(mixOutAt(pts(0, 180_000, 190_000), 200)).toBe(180);
    expect(mixOutAt(null, 200)).toBe(200);
  });

  it("starts an incoming track where its sound does", () => {
    expect(startAt(pts(1_500, 180_000, 190_000))).toBe(1.5);
    expect(startAt(pts(0, 180_000, 190_000))).toBe(0);
    expect(startAt(null)).toBe(0);
  });

  it("asks about whole seconds the server accepts", () => {
    expect(pointsSeconds(6)).toBe(6);
    expect(pointsSeconds(0.4)).toBe(1);
    expect(pointsSeconds(30)).toBe(20);
  });

  it("knows the next track of an album", () => {
    expect(continuesAlbum(entry(1, 9, 3), entry(2, 9, 4))).toBe(true);
    expect(continuesAlbum(entry(1, 9, 3), entry(2, 9, 6))).toBe(false);
    expect(continuesAlbum(entry(1, 9, 3), entry(2, 8, 4))).toBe(false);
    expect(continuesAlbum(undefined, entry(2, 9, 4))).toBe(false);
  });
});
