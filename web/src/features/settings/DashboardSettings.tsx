import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { clsx } from "clsx";
import { Cpu, Globe, Home, Square, Tv } from "lucide-react";
import { useState } from "react";
import { api, imageUrl, unwrap } from "@/api/client";
import type { components } from "@/api/schema.gen";
import { Card, Spinner } from "@/components/ui";
import { t, tk } from "@/i18n";
import { ResourcesCard, WatchStatsCard } from "./ServerStats";
import { StorageCard } from "./StorageCard";

type Session = components["schemas"]["PlaybackSessionInfo"];
type LiveSession = components["schemas"]["LiveSessionInfo"];

const methodLabel = { direct_play: tk("Direct Play"), direct_stream: tk("Direct Stream"), transcode: tk("Transcode") } as const;
const encoderLabel: Record<string, string> = { nvenc: "NVIDIA NVENC", qsv: "Intel Quick Sync", vaapi: "VA-API", software: "CPU", copy: tk("Copy") };

function mbps(kbps: number) {
  return `${(kbps / 1000).toFixed(1)} Mbps`;
}

function time(ms: number) {
  const s = Math.floor(ms / 1000);
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  return h ? `${h}:${String(m).padStart(2, "0")}:${String(s % 60).padStart(2, "0")}` : `${m}:${String(s % 60).padStart(2, "0")}`;
}

function Stat({ label, value, hint }: { label: string; value: string; hint?: string }) {
  return (
    <div className="rounded-lg border border-border bg-surface p-4">
      <div className="text-xs tracking-wider text-faint uppercase hyphens-auto break-words">{label}</div>
      <div className="mt-1 text-2xl font-semibold tabular-nums">{value}</div>
      {hint && <div className="mt-0.5 text-xs text-muted">{hint}</div>}
    </div>
  );
}

function SessionCard({ s }: { s: Session }) {
  const qc = useQueryClient();
  const stop = useMutation({
    mutationFn: () => unwrap(api.DELETE("/playback/sessions/{sessionId}", { params: { path: { sessionId: s.id } } })),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["dashboard"] }),
  });
  const pct = s.durationMs ? Math.min(100, (s.positionMs / s.durationMs) * 100) : 0;
  return (
    <li className="flex gap-4 rounded-lg border border-border bg-surface p-3">
      <div className="aspect-video w-40 shrink-0 overflow-hidden rounded bg-surface-3">{s.imageId && <img src={imageUrl(s.imageId, 160)} alt="" className="size-full object-cover" />}</div>
      <div className="min-w-0 flex-1 space-y-1">
        <div className="flex items-start gap-2">
          <div className="min-w-0 flex-1">
            <div className="truncate font-medium">{s.title}</div>
            {s.subtitle && <div className="truncate text-xs text-muted">{s.subtitle}</div>}
          </div>
          <button onClick={() => stop.mutate()} className="rounded p-1.5 text-muted hover:bg-surface-2 hover:text-danger" title={t("Stop this stream")} aria-label={t("Stop {title}", { title: s.title })}>
            <Square className="size-4" />
          </button>
        </div>
        <div className="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted">
          <span className="font-medium text-text">{s.userName}</span>
          <span>{s.deviceName}</span>
          <span className="flex items-center gap-1">
            {s.networkClass === "remote" ? <Globe className="size-3" /> : <Home className="size-3" />}
            {s.networkClass === "remote" ? t("Remote") : t("Local")}
            {s.clientIp ? ` · ${s.clientIp}` : ""}
          </span>
        </div>
        <div className="flex flex-wrap items-center gap-2 text-xs">
          <span
            className={clsx("rounded px-1.5 py-0.5 font-medium", s.method === "transcode" ? "bg-accent/15 text-accent" : "bg-success/15 text-success")}
            title={s.reasons?.join("\n")}
          >
            {t(methodLabel[s.method])}
          </span>
          <span className="text-muted">{s.summary}</span>
          {s.encoder && (
            <span className="flex items-center gap-1 text-muted">
              <Cpu className="size-3" /> {t(encoderLabel[s.encoder] ?? s.encoder)}
            </span>
          )}
          <span className="text-muted">{mbps(s.bitrateKbps)}</span>
          {s.state === "paused" && <span className="text-faint">{t("Paused")}</span>}
        </div>
        {s.reasons && s.reasons.length > 0 && <div className="truncate text-[11px] text-faint">{s.reasons.join(" · ")}</div>}
        <div className="flex items-center gap-2 pt-1">
          <div className="h-1 flex-1 overflow-hidden rounded-full bg-surface-3">
            <div className="h-full bg-accent" style={{ width: `${pct}%` }} />
          </div>
          <span className="text-[11px] text-muted tabular-nums">
            {time(s.positionMs)} / {time(s.durationMs)}
          </span>
        </div>
      </div>
    </li>
  );
}

/** A channel's logo, or an icon when it has none (or it doesn't load). */
function LiveLogo({ url }: { url?: string }) {
  const [broken, setBroken] = useState(false);
  if (!url || broken) return <Tv className="size-6 text-faint" />;
  return <img src={url} alt="" className="max-h-full max-w-full object-contain p-2" onError={() => setBroken(true)} />;
}

const clock = (iso: string) => new Date(iso).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });

/** A Live TV channel, or a film on demand passed through from its source, being watched (ADM-10). */
export function LiveSessionCard({ s, now }: { s: LiveSession; now: number }) {
  const qc = useQueryClient();
  const stop = useMutation({
    mutationFn: () =>
      s.kind === "live"
        ? unwrap(api.DELETE("/livetv/sessions/{sessionId}", { params: { path: { sessionId: s.id }, query: { everyone: true } } }))
        : unwrap(api.DELETE("/livetv/vod/sessions/{sessionId}", { params: { path: { sessionId: s.id } } })),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["dashboard"] }),
  });
  const p = s.programme;
  const start = p ? new Date(p.start).getTime() : 0;
  const done = p ? now - start : (s.positionMs ?? 0);
  const total = p ? new Date(p.end).getTime() - start : (s.durationMs ?? 0);
  return (
    <li className="flex gap-4 rounded-lg border border-border bg-surface p-3" data-testid="live-session">
      <div className="flex aspect-video w-40 shrink-0 items-center justify-center overflow-hidden rounded bg-surface-3">
        <LiveLogo url={s.logoUrl} />
      </div>
      <div className="min-w-0 flex-1 space-y-1">
        <div className="flex items-start gap-2">
          <div className="min-w-0 flex-1">
            <div className="flex items-center gap-2">
              <span className="truncate font-medium">{s.title}</span>
              <span className="shrink-0 rounded bg-danger/15 px-1.5 py-0.5 text-[10px] font-semibold text-danger uppercase">{s.kind === "live" ? t("Live") : t("VOD")}</span>
            </div>
            {p && <div className="truncate text-xs text-muted">{p.subtitle ? `${p.title} · ${p.subtitle}` : p.title}</div>}
          </div>
          <button
            onClick={() => stop.mutate()}
            disabled={stop.isPending}
            className="rounded p-1.5 text-muted hover:bg-surface-2 hover:text-danger"
            title={t("Stop this stream")}
            aria-label={t("Stop {title}", { title: s.title })}
          >
            <Square className="size-4" />
          </button>
        </div>
        <div className="flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-muted">
          <span className="font-medium text-text">{s.viewers.join(", ")}</span>
          {s.deviceName && <span>{s.deviceName}</span>}
          {s.networkClass && (
            <span className="flex items-center gap-1">
              {s.networkClass === "remote" ? <Globe className="size-3" /> : <Home className="size-3" />}
              {s.networkClass === "remote" ? t("Remote") : t("Local")}
              {s.clientIp ? ` · ${s.clientIp}` : ""}
            </span>
          )}
        </div>
        <div className="flex flex-wrap items-center gap-2 text-xs">
          <span className={clsx("rounded px-1.5 py-0.5 font-medium", s.method === "transcode" ? "bg-accent/15 text-accent" : "bg-success/15 text-success")}>
            {s.method === "transcode" ? t("Transcode") : t("Direct Stream")}
          </span>
          {s.encoder && (
            <span className="flex items-center gap-1 text-muted">
              <Cpu className="size-3" /> {t(encoderLabel[s.encoder] ?? s.encoder)}
            </span>
          )}
          {s.bitrateKbps ? <span className="text-muted">{mbps(s.bitrateKbps)}</span> : null}
          {s.fromRecording && <span className="text-muted">{t("From the recording in progress")}</span>}
          {s.state === "paused" && <span className="text-faint">{t("Paused")}</span>}
        </div>
        {total > 0 && (
          <div className="flex items-center gap-2 pt-1">
            <div className="h-1 flex-1 overflow-hidden rounded-full bg-surface-3">
              <div className="h-full bg-accent" style={{ width: `${Math.min(100, Math.max(0, (done / total) * 100))}%` }} />
            </div>
            <span className="text-[11px] text-muted tabular-nums">{p ? `${clock(p.start)} – ${clock(p.end)}` : `${time(done)} / ${time(total)}`}</span>
          </div>
        )}
      </div>
    </li>
  );
}

type Sample = components["schemas"]["BandwidthSample"];

/** Local and remote bandwidth over the last hour, stacked (ADM-10). */
/** A round axis maximum (1, 2, 5 × 10ⁿ Mbps) at or above the value. */
function niceMaxKbps(kbps: number) {
  const m = Math.max(kbps, 1000) / 1000;
  const p = 10 ** Math.floor(Math.log10(m));
  const step = [1, 2, 2.5, 5, 10].find((f) => f * p >= m) ?? 10;
  return step * p * 1000;
}

const axisMbps = (kbps: number) => `${+(kbps / 1000).toFixed(1)} Mbps`;

/**
 * Estimated stream bitrate over the last hour, one sample a minute (kept in memory,
 * so it starts empty after a restart). Labels are HTML over the SVG so they don't stretch.
 */
export function BandwidthChart({ samples, uploadKbps }: { samples: Sample[]; uploadKbps?: number }) {
  const W = 600;
  const H = 140;
  const total = (p: Sample) => p.localKbps + p.remoteKbps;
  const peak = Math.max(0, ...samples.map(total));
  if (samples.length < 2 || peak <= 0) {
    return (
      <div className="flex h-36 flex-col items-center justify-center gap-1 rounded-md border border-dashed border-border text-center" data-testid="bandwidth-empty">
        <p className="text-sm font-medium text-muted">{t("No streaming in the last hour")}</p>
        <p className="text-xs text-faint">{uploadKbps ? `${t("Upload speed {speed}.", { speed: mbps(uploadKbps) })} ` : ""}
          {t("The chart fills in a minute at a time while something plays.")}</p>
      </div>
    );
  }
  const max = niceMaxKbps(Math.max(peak, uploadKbps ?? 0) * 1.05);
  // The newest sample is "now" on the server, so the window ends there.
  const end = new Date(samples.at(-1)!.at).getTime();
  const start = end - 60 * 60 * 1000;
  const x = (iso: string) => Math.max(0, ((new Date(iso).getTime() - start) / (60 * 60 * 1000)) * W);
  const y = (kbps: number) => H - (kbps / max) * H;
  const pct = (kbps: number) => `${(1 - kbps / max) * 100}%`;
  const area = (top: (x: Sample) => number, bottom: (x: Sample) => number) => {
    const upper = samples.map((p) => `${x(p.at).toFixed(1)},${y(top(p)).toFixed(1)}`);
    const lower = [...samples].reverse().map((p) => `${x(p.at).toFixed(1)},${y(bottom(p)).toFixed(1)}`);
    return `M${upper.join("L")}L${lower.join("L")}Z`;
  };
  return (
    <figure data-testid="bandwidth-chart">
      <div className="flex gap-2">
        {/* Y axis */}
        <div className="relative h-36 w-16 shrink-0 text-right text-[10px] text-faint tabular-nums" aria-hidden>
          <span className="absolute right-0 -translate-y-1/2" style={{ top: 0 }}>
            {axisMbps(max)}
          </span>
          <span className="absolute right-0 -translate-y-1/2" style={{ top: "50%" }}>
            {axisMbps(max / 2)}
          </span>
          <span className="absolute right-0 -translate-y-full" style={{ top: "100%" }}>
            0
          </span>
        </div>
        <div className="relative h-36 min-w-0 flex-1">
          <svg viewBox={`0 0 ${W} ${H}`} preserveAspectRatio="none" className="absolute inset-0 h-full w-full overflow-visible" role="img" aria-label={t("Bandwidth over the last hour, peak {speed}", { speed: mbps(peak) })}>
            {[0, 0.5, 1].map((f) => (
              <line key={f} x1={0} x2={W} y1={H * f} y2={H * f} className="stroke-border" strokeWidth={1} vectorEffect="non-scaling-stroke" />
            ))}
            <path d={area((p) => p.localKbps, () => 0)} className="fill-accent/50" />
            <path d={area(total, (p) => p.localKbps)} className="fill-chart-1/50" />
            <line x1={0} x2={W} y1={y(peak)} y2={y(peak)} className="stroke-muted" strokeDasharray="2 3" strokeWidth={1} vectorEffect="non-scaling-stroke" />
            {uploadKbps ? <line x1={0} x2={W} y1={y(uploadKbps)} y2={y(uploadKbps)} className="stroke-danger" strokeDasharray="4 4" strokeWidth={1.5} vectorEffect="non-scaling-stroke" /> : null}
          </svg>
          <span className="pointer-events-none absolute left-1 -translate-y-full rounded bg-surface/80 px-1 text-[10px] text-muted tabular-nums" style={{ top: pct(peak) }}>
            {t("Peak {speed}", { speed: mbps(peak) })}
          </span>
          {uploadKbps ? (
            <span className="pointer-events-none absolute right-1 -translate-y-full rounded bg-surface/80 px-1 text-[10px] text-danger tabular-nums" style={{ top: pct(uploadKbps) }}>
              {t("Upload speed {speed}", { speed: mbps(uploadKbps) })}
            </span>
          ) : null}
        </div>
      </div>
      {/* X axis */}
      <div className="mt-1 ml-18 flex justify-between text-[10px] text-faint" aria-hidden>
        <span>{t("60 min ago")}</span>
        <span>{t("30 min ago")}</span>
        <span>{t("Now")}</span>
      </div>
      <figcaption className="mt-2 flex flex-wrap gap-x-5 gap-y-1 text-xs text-muted">
        <span className="flex items-center gap-1.5">
          <span className="size-2.5 rounded-sm bg-accent/70" /> {t("Local")}
        </span>
        <span className="flex items-center gap-1.5">
          <span className="size-2.5 rounded-sm bg-chart-1/70" /> {t("Remote")}
        </span>
        {uploadKbps ? (
          <span className="flex items-center gap-1.5">
            <span className="h-px w-3 border-t border-dashed border-danger" /> {t("Upload speed")}
          </span>
        ) : null}
        <span className="ml-auto">{t("Estimated stream bitrate, sampled each minute")}</span>
      </figcaption>
    </figure>
  );
}

export function DashboardSettings() {
  const sessions = useQuery({ queryKey: ["dashboard", "sessions"], queryFn: () => unwrap(api.GET("/playback/sessions")), refetchInterval: 3000 });
  // Live TV, and films on demand passed through from their source, are listed separately.
  const live = useQuery({ queryKey: ["dashboard", "live"], queryFn: () => unwrap(api.GET("/livetv/sessions")), refetchInterval: 3000 });
  const status = useQuery({ queryKey: ["dashboard", "status"], queryFn: () => unwrap(api.GET("/system/status")), refetchInterval: 5000 });
  const st = status.data;
  return (
    <div className="space-y-6">
      {st && (
        <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
          <Stat label={t("Streams")} value={String(st.activeStreams)} hint={st.activeStreams ? undefined : t("Nothing playing")} />
          <Stat label={t("Transcodes")} value={`${st.activeTranscodes} / ${st.maxTranscodes}`} hint={st.encoders.map((e) => t(encoderLabel[e] ?? e)).join(" → ")} />
          <Stat label={t("Local")} value={mbps(st.localKbps)} />
          <Stat label={t("Remote")} value={mbps(st.remoteKbps)} hint={st.uploadSpeedKbps ? t("of {speed} upload", { speed: mbps(st.uploadSpeedKbps) }) : t("Set upload speed in Remote Access")} />
        </div>
      )}
      {st && (
        <Card title={t("Bandwidth")} description={t("The last hour. Starts empty after the server restarts.")}>
          <BandwidthChart samples={st.bandwidthHistory ?? []} uploadKbps={st.uploadSpeedKbps} />
        </Card>
      )}
      <Card title={t("Now playing")}>
        {sessions.isPending && <Spinner />}
        {sessions.data?.length === 0 && !live.isPending && !live.data?.length && (
          <p className="flex items-center gap-2 text-sm text-muted">
            <Tv className="size-4" /> {t("Nobody is watching right now.")}
          </p>
        )}
        <ul className="space-y-3">
          {live.data?.map((s) => (
            <LiveSessionCard key={s.id} s={s} now={live.dataUpdatedAt} />
          ))}
          {sessions.data?.map((s) => (
            <SessionCard key={s.id} s={s} />
          ))}
        </ul>
      </Card>
      {st && <ResourcesCard status={st} />}
      <WatchStatsCard />
      <StorageCard />
    </div>
  );
}
