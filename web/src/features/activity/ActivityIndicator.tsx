import { useQuery, useQueryClient } from "@tanstack/react-query";
import { clsx } from "clsx";
import { Activity, Square } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { api, unwrap } from "@/api/client";
import { Link } from "@tanstack/react-router";
import { useCancelScan } from "@/api/queries";
import type { components } from "@/api/schema.gen";
import { t } from "@/i18n";

type Task = components["schemas"]["ActivityTask"];

function taskDetail(task: Task) {
  const p = task.progress;
  // VOD downloads: sizes, speed and time left, or why the queue waits.
  if (task.kind === "download") return p?.current ?? (task.state === "queued" ? t("Waiting…") : "");
  if (task.kind === "optimize") return p && p.total > 0 ? `${Math.round((p.done / p.total) * 100)}%` : "";
  // A Live TV recording in progress: time left.
  if (isRecording(task)) return p?.current ?? "";
  if (task.state === "queued" || !p) return t("Waiting…");
  if (task.id.startsWith("live:")) return t("Live");
  if (task.kind === "stream") {
    if (!p.total) return "";
    const fmt = (s: number) => `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
    return `${fmt(p.done)} / ${fmt(p.total)}`;
  }
  if (p.phase === "walking") return t("Finding files…");
  if (p.phase === "cleanup") return t("Finishing up…");
  return t("{done} of {total}", { done: p.done, total: p.total });
}

/** Stops what a stream's line is about: a library playback, a Live TV channel or a film on demand. */
export function stopStream(taskId: string) {
  const [kind, sessionId = ""] = taskId.split(":");
  const path = { sessionId };
  if (kind === "live") return api.DELETE("/livetv/sessions/{sessionId}", { params: { path, query: { everyone: true } } });
  if (kind === "vod") return api.DELETE("/livetv/vod/sessions/{sessionId}", { params: { path } });
  return api.DELETE("/playback/sessions/{sessionId}", { params: { path } });
}

const isRecording = (t: Task) => t.id.startsWith("recording:");

function pct(t: Task) {
  const p = t.progress;
  return p && p.total > 0 && (p.phase === "probing" || p.phase === "metadata") ? Math.round((p.done / p.total) * 100) : null;
}

/**
 * Header activity indicator: pulses while the server is busy and opens a panel
 * listing scans and metadata work. Streams join this list once playback lands (M3).
 */
export function ActivityIndicator() {
  const qc = useQueryClient();
  const cancel = useCancelScan();
  const [open, setOpen] = useState(false);
  const ref = useRef<HTMLDivElement>(null);
  const activity = useQuery({
    queryKey: ["activity"],
    queryFn: () => unwrap(api.GET("/activity")),
    refetchInterval: (q) => (q.state.data?.tasks.length ? 2000 : 10000),
    refetchIntervalInBackground: false,
  });
  const tasks = activity.data?.tasks ?? [];
  const busy = tasks.length > 0;

  // When work finishes, refresh library counts and lists.
  const prevBusy = useRef(false);
  useEffect(() => {
    if (prevBusy.current && !busy) {
      qc.invalidateQueries({ queryKey: ["libraries"] });
      qc.invalidateQueries({ queryKey: ["items"] });
    }
    prevBusy.current = busy;
  }, [busy, qc]);

  useEffect(() => {
    if (!open) return;
    const onDown = (e: MouseEvent) => !ref.current?.contains(e.target as Node) && setOpen(false);
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && setOpen(false);
    document.addEventListener("mousedown", onDown);
    document.addEventListener("keydown", onKey);
    return () => {
      document.removeEventListener("mousedown", onDown);
      document.removeEventListener("keydown", onKey);
    };
  }, [open]);

  return (
    <div className="relative" ref={ref}>
      <button
        onClick={() => setOpen((v) => !v)}
        className={clsx("relative rounded p-1.5 hover:bg-surface-2", busy ? "text-accent" : "text-muted hover:text-text")}
        aria-label={busy ? t("Activity: {count} running", { count: tasks.length }) : t("Activity")}
        aria-expanded={open}
        title={t("Activity")}
      >
        <Activity className={clsx("size-5", busy && "animate-pulse")} />
        {busy && (
          <span className="absolute -top-0.5 -right-0.5 flex size-4 items-center justify-center rounded-full bg-accent text-[10px] font-bold text-on-accent">
            {tasks.length}
          </span>
        )}
      </button>
      {open && (
        <div className="absolute right-0 z-40 mt-2 w-80 overflow-hidden rounded-lg border border-border bg-surface shadow-2xl">
          <div className="border-b border-border px-4 py-2.5 text-sm font-semibold">{t("Activity")}</div>
          {!busy && <p className="px-4 py-6 text-center text-sm text-muted">{t("Nothing is running.")}</p>}
          <ul className="max-h-96 divide-y divide-border overflow-y-auto">
            {tasks.map((task) => {
              const percent = pct(task);
              return (
                <li key={task.id} className="px-4 py-3">
                  <div className="flex items-start gap-2">
                    <div className="min-w-0 flex-1">
                      <div className="truncate text-sm font-medium">{task.title}</div>
                      <div className="text-xs text-muted">{taskDetail(task)}</div>
                    </div>
                    {(task.libraryId || task.kind === "stream") && (
                      <button
                        className="rounded p-1 text-muted hover:bg-surface-2 hover:text-text"
                        aria-label={t("Stop: {title}", { title: task.title })}
                        title={t("Stop")}
                        onClick={() => {
                          if (task.kind === "stream")
                            void stopStream(task.id)
                              .then(() => activity.refetch())
                              .catch(() => {});
                          else if (task.libraryId) cancel.mutate(task.libraryId);
                        }}
                      >
                        <Square className="size-3.5" />
                      </button>
                    )}
                  </div>
                  {task.state === "running" && (
                    <div className="mt-2 h-1 overflow-hidden rounded-full bg-surface-3">
                      <div
                        className={clsx("h-full bg-accent", percent === null && "w-1/3 animate-pulse")}
                        style={percent === null ? undefined : { width: `${percent}%` }}
                      />
                    </div>
                  )}
                  {task.progress?.current && task.kind !== "download" && !isRecording(task) && (
                    <div className="mt-1 truncate text-[11px] text-faint">{task.progress.current}</div>
                  )}
                  {task.kind === "optimize" && (
                    <Link to="/settings/$section" params={{ section: "library-health" }} onClick={() => setOpen(false)} className="mt-1 inline-block text-[11px] text-muted hover:text-text">
                      {t("Open Library Health")}
                    </Link>
                  )}
                  {isRecording(task) && (
                    <Link to="/livetv" search={{ tab: "recordings" }} onClick={() => setOpen(false)} className="mt-1 inline-block text-[11px] text-muted hover:text-text">
                      {t("Open Live TV recordings")}
                    </Link>
                  )}
                  {task.kind === "download" && (
                    <Link to="/settings/$section" params={{ section: "vod" }} hash="downloads" onClick={() => setOpen(false)} className="mt-1 inline-block text-[11px] text-muted hover:text-text">
                      {t("Open downloads")}
                    </Link>
                  )}
                </li>
              );
            })}
          </ul>
          <Link to="/settings/$section" params={{ section: "dashboard" }} onClick={() => setOpen(false)} className="block border-t border-border px-4 py-2 text-xs text-muted hover:text-text">
            {t("Open dashboard")}
          </Link>
        </div>
      )}
    </div>
  );
}
