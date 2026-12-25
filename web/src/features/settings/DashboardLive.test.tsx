import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type { components } from "@/api/schema.gen";
import { stopStream } from "@/features/activity/ActivityIndicator";
import { LiveSessionCard } from "./DashboardSettings";

type LiveSession = components["schemas"]["LiveSessionInfo"];

const { del } = vi.hoisted(() => ({ del: vi.fn(() => Promise.resolve({})) }));
vi.mock("@/api/client", async (orig) => {
  const real = await orig<typeof import("@/api/client")>();
  return { ...real, api: { ...real.api, DELETE: del } };
});

const now = Date.parse("2026-12-24T18:15:00Z");
const channel: LiveSession = {
  id: "abc",
  kind: "live",
  title: "News One",
  viewers: ["Ann", "Bob"],
  deviceName: "Living Room",
  networkClass: "local",
  method: "transcode",
  encoder: "nvenc",
  bitrateKbps: 5200,
  state: "playing",
  startedAt: "2026-12-24T18:05:00Z",
  programme: { id: 1, start: "2026-12-24T18:00:00Z", end: "2026-12-24T19:00:00Z", title: "Evening News" },
};
const render = (s: LiveSession) =>
  renderToStaticMarkup(
    <QueryClientProvider client={new QueryClient()}>
      <LiveSessionCard s={s} now={now} />
    </QueryClientProvider>,
  );

describe("LiveSessionCard", () => {
  it("shows the channel, what's on, who's watching and how", () => {
    const html = render(channel);
    for (const text of ["News One", "Evening News", "Ann, Bob", "Living Room", "Transcode", "NVIDIA NVENC", "5.2 Mbps", "Live"]) expect(html).toContain(text);
    expect(html).toContain("width:25%"); // a quarter of the way through the programme
  });

  it("does without a guide, device or bitrate", () => {
    const html = render({ ...channel, programme: undefined, deviceName: undefined, bitrateKbps: undefined, networkClass: undefined, method: "copy", encoder: undefined });
    expect(html).toContain("Direct Stream");
    expect(html).not.toContain("width:");
    expect(html).not.toContain("Mbps");
  });

  it("shows how far a film on demand is", () => {
    const html = render({ id: "f", kind: "vod", title: "A Film", viewers: ["Ann"], method: "copy", state: "paused", startedAt: channel.startedAt, positionMs: 600_000, durationMs: 6_000_000 });
    for (const text of ["VOD", "Paused", "10:00 / 1:40:00", "width:10%"]) expect(html).toContain(text);
  });
});

describe("stopStream", () => {
  beforeEach(() => del.mockClear());
  it("stops the kind of stream the line is about", () => {
    void stopStream("live:abc");
    expect(del).toHaveBeenLastCalledWith("/livetv/sessions/{sessionId}", { params: { path: { sessionId: "abc" }, query: { everyone: true } } });
    void stopStream("vod:def");
    expect(del).toHaveBeenLastCalledWith("/livetv/vod/sessions/{sessionId}", { params: { path: { sessionId: "def" } } });
    void stopStream("stream:ghi");
    expect(del).toHaveBeenLastCalledWith("/playback/sessions/{sessionId}", { params: { path: { sessionId: "ghi" } } });
  });
});
