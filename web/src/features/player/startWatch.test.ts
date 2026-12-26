import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { START_LIMIT_MS, watchStart } from "./startWatch";

// A page and a video, as far as watchStart needs them.
class Page extends EventTarget {
  hidden = false;
}
let page = new Page();
const show = (visible: boolean) => {
  page.hidden = !visible;
  page.dispatchEvent(new Event("visibilitychange"));
};

beforeEach(() => {
  vi.useFakeTimers();
  page = new Page();
  vi.stubGlobal("document", page);
  vi.stubGlobal("window", globalThis);
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

function setup() {
  const video = new EventTarget() as HTMLVideoElement;
  const s = { started: false, held: vi.fn(), failed: vi.fn() };
  const stop = watchStart(video, { started: () => s.started, held: s.held, failed: s.failed });
  return { video, s, stop };
}

it("fails a stream that hasn't started in 20 seconds in view", () => {
  const { video, s } = setup();
  video.dispatchEvent(new Event("loadstart"));
  vi.advanceTimersByTime(START_LIMIT_MS - 1);
  expect(s.failed).not.toHaveBeenCalled();
  vi.advanceTimersByTime(1);
  expect(s.failed).toHaveBeenCalledTimes(1);
  expect(s.held).not.toHaveBeenCalled();
});

it("leaves a stream that started alone", () => {
  const { s } = setup();
  s.started = true;
  vi.advanceTimersByTime(START_LIMIT_MS * 3);
  show(false);
  show(true);
  vi.advanceTimersByTime(START_LIMIT_MS * 3);
  expect(s.failed).not.toHaveBeenCalled();
  expect(s.held).not.toHaveBeenCalled();
});

it("doesn't fail a video the browser holds back in a hidden tab: it starts afresh in view", () => {
  page.hidden = true;
  const { s } = setup();
  vi.advanceTimersByTime(START_LIMIT_MS * 30);
  expect(s.failed).not.toHaveBeenCalled();
  expect(s.held).not.toHaveBeenCalled();
  show(true);
  expect(s.held).toHaveBeenCalledTimes(1);
  expect(s.failed).not.toHaveBeenCalled();
});

it("gives a held video its full 20 seconds when the tab is back sooner", () => {
  page.hidden = true;
  const { video, s } = setup();
  vi.advanceTimersByTime(START_LIMIT_MS - 1000);
  show(true);
  video.dispatchEvent(new Event("loadstart"));
  vi.advanceTimersByTime(START_LIMIT_MS - 1);
  expect(s.failed).not.toHaveBeenCalled();
  vi.advanceTimersByTime(1);
  expect(s.failed).toHaveBeenCalledTimes(1);
});

it("still fails one that loads in a hidden tab and never starts", () => {
  page.hidden = true;
  const { video, s } = setup();
  video.dispatchEvent(new Event("loadstart"));
  vi.advanceTimersByTime(START_LIMIT_MS);
  expect(s.failed).toHaveBeenCalledTimes(1);
});

it("starts over when the computer slept through the 20 seconds", () => {
  const { video, s } = setup();
  video.dispatchEvent(new Event("loadstart"));
  vi.setSystemTime(Date.now() + 60_000); // the clock moved on, the timer didn't
  vi.advanceTimersByTime(START_LIMIT_MS);
  expect(s.failed).not.toHaveBeenCalled();
  vi.advanceTimersByTime(START_LIMIT_MS);
  expect(s.failed).toHaveBeenCalledTimes(1);
});

it("stops watching when told to", () => {
  const { s, stop } = setup();
  stop();
  show(true);
  vi.advanceTimersByTime(START_LIMIT_MS * 2);
  expect(s.failed).not.toHaveBeenCalled();
});
