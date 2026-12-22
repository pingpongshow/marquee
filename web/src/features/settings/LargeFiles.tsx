import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Link } from "@tanstack/react-router";
import { clsx } from "clsx";
import { ArrowLeft, Ban, Pause, Pencil, Play, Plus, RotateCcw, Trash2, Undo2 } from "lucide-react";
import { useMemo, useState } from "react";
import { api, unwrap } from "@/api/client";
import { librariesQuery } from "@/api/queries";
import type { components } from "@/api/schema.gen";
import { Alert, Badge, Button, Dialog, Field, Input, Select, Spinner, Toggle } from "@/components/ui";
import { toast } from "@/components/Toast";
import { t, tk, tn, tr } from "@/i18n";

type LargeFile = components["schemas"]["LargeFile"];
type Job = components["schemas"]["OptimizeJob"];
type JobState = components["schemas"]["OptimizeJobState"];
type Preset = components["schemas"]["OptimizePreset"];
type OptimizeSettings = components["schemas"]["OptimizeSettings"];
type OptimizeConfig = components["schemas"]["OptimizeConfig"];

const PAGE = 50;

/** Sizes in decimal units (as drives are sold), one decimal place. */
export function size(n: number) {
  const units = ["B", "KB", "MB", "GB", "TB"];
  let i = 0;
  let v = n;
  while (Math.abs(v) >= 1000 && i < units.length - 1) {
    v /= 1000;
    i++;
  }
  return i === 0 ? `${v} B` : `${v.toFixed(1)} ${units[i]}`;
}

function resolutionLabel(w: number, h: number) {
  if (w >= 3200 || h >= 2000) return "4K";
  if (w >= 1700 || h >= 1000) return "1080p";
  if (w >= 1200 || h >= 700) return "720p";
  return "SD";
}

const codecLabels: Record<string, string> = { h264: "H.264", hevc: "HEVC", mpeg2video: "MPEG-2", vc1: "VC-1", mpeg4: "MPEG-4", av1: "AV1", vp9: "VP9" };

function duration(ms: number) {
  const m = Math.round(ms / 60000);
  return m >= 60 ? t("{hours} h {minutes} min", { hours: Math.floor(m / 60), minutes: m % 60 }) : tn("{count} min", "{count} min", m);
}

function eta(s: number) {
  if (s >= 3600) return t("{hours} h {minutes} min left", { hours: Math.floor(s / 3600), minutes: Math.round((s % 3600) / 60) });
  if (s >= 60) return tn("{count} min left", "{count} min left", Math.round(s / 60));
  return tn("{count} s left", "{count} s left", s);
}

const stateLabel: Record<JobState, string> = {
  queued: tk("Queued"),
  running: tk("Optimizing"),
  verifying: tk("Checking"),
  done: tk("Optimized"),
  failed: tk("Failed"),
  cancelled: tk("Cancelled"),
  skipped: tk("Skipped"),
  restored: tk("Restored"),
};

function StateBadge({ state }: { state: JobState }) {
  const tone = state === "failed" ? "danger" : state === "running" || state === "verifying" || state === "done" ? "accent" : "muted";
  return <Badge tone={tone}>{t(stateLabel[state])}</Badge>;
}

const configQuery = { queryKey: ["optimize", "settings"], queryFn: () => unwrap(api.GET("/optimize/settings")) };

const summaryQuery = {
  queryKey: ["optimize", "jobs", "summary"],
  queryFn: () => unwrap(api.GET("/optimize/jobs", { params: { query: { view: "history", limit: 1 } } })),
};

/** The Large files entry on the Library Health overview, with how much space it has saved. */
export function LargeFilesEntry({ onOpen }: { onOpen: () => void }) {
  const summary = useQuery(summaryQuery);
  const s = summary.data;
  return (
    <button
      onClick={onOpen}
      className="flex w-full items-center gap-4 rounded-lg border border-l-4 border-border border-l-chart-1 bg-surface px-4 py-3 text-left hover:bg-surface-2"
      data-testid="large-files-entry"
    >
      <span className="min-w-0 flex-1">
        <span className="block font-medium">{t("Large files")}</span>
        <span className="block text-sm text-muted">{t("Movies and episodes bigger than they need to be. Queue them to be re-encoded smaller, on the GPU where possible.")}</span>
      </span>
      {s && s.optimized > 0 && (
        <span className="text-right text-sm">
          <span className="block font-semibold text-success">{t("{size} saved", { size: size(s.savedBytes) })}</span>
          <span className="block text-xs text-muted">{tn("{count} optimized", "{count} optimized", s.optimized)}</span>
        </span>
      )}
    </button>
  );
}

type Tab = "files" | "queue" | "history" | "settings";

/** Library Health → Large files: find oversized files, queue them, follow the queue. Admins only. */
export function LargeFilesTool({ onBack }: { onBack: () => void }) {
  const qc = useQueryClient();
  const [tab, setTab] = useState<Tab>("files");
  const config = useQuery(configQuery);
  const resume = useMutation({
    mutationFn: (c: OptimizeConfig) => unwrap(api.PUT("/optimize/settings", { body: { ...c.settings, paused: false } })),
    onSuccess: (c) => {
      qc.setQueryData(configQuery.queryKey, c);
      qc.invalidateQueries({ queryKey: ["optimize", "jobs"] });
    },
    onError: (e) => toast(e.message, { tone: "error" }),
  });
  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center gap-3">
        <Button variant="ghost" size="sm" onClick={onBack}>
          <ArrowLeft className="size-4" /> {t("All checks")}
        </Button>
        <h2 className="text-lg font-semibold">{t("Large files")}</h2>
      </div>
      <div role="tablist" className="flex gap-1 border-b border-border">
        {(
          [
            ["files", t("Files")],
            ["queue", t("Queue")],
            ["history", t("History")],
            ["settings", t("Settings")],
          ] as const
        ).map(([id, label]) => (
          <button
            key={id}
            role="tab"
            aria-selected={tab === id}
            onClick={() => setTab(id)}
            className={clsx("-mb-px border-b-2 px-3 py-2 text-sm", tab === id ? "border-accent text-text" : "border-transparent text-muted hover:text-text")}
          >
            {label}
          </button>
        ))}
      </div>
      {config.isPending && <Spinner />}
      {config.isError && <Alert tone="error">{config.error.message}</Alert>}
      {config.data?.settings.paused && (
        <Alert tone="info">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <span>{t("The queue is paused: nothing is converted until you resume it.")}</span>
            <Button size="sm" variant="secondary" loading={resume.isPending} onClick={() => config.data && resume.mutate(config.data)}>
              <Play className="size-4" /> {t("Resume queue")}
            </Button>
          </div>
        </Alert>
      )}
      {config.data && tab === "files" && <FilesTab config={config.data} onQueued={() => setTab("queue")} />}
      {config.data && tab === "queue" && <JobsTab config={config.data} history={false} />}
      {config.data && tab === "history" && <JobsTab config={config.data} history />}
      {config.data && tab === "settings" && <SettingsTab config={config.data} />}
    </div>
  );
}

// ---------- Files ----------

type Filters = {
  libraryId?: number;
  type?: "movie" | "episode";
  minSizeGb?: number;
  minBitrateMbps?: number;
  minGbPerHour?: number;
  resolution?: 2160 | 1080 | 720 | 480;
  codecs: string[];
  hdr?: "yes" | "no";
  optimized?: "yes" | "no";
  skipped?: "yes" | "no";
  sort: "size" | "bitrate" | "perHour" | "title" | "savings";
};

function numberOrUndefined(v: string) {
  const n = Number(v);
  return v.trim() === "" || !Number.isFinite(n) || n <= 0 ? undefined : n;
}

function FilesTab({ config, onQueued }: { config: OptimizeConfig; onQueued: () => void }) {
  const qc = useQueryClient();
  const libraries = useQuery(librariesQuery);
  const [filters, setFilters] = useState<Filters>({ minSizeGb: 10, codecs: [], sort: "size" });
  const [presetId, setPresetId] = useState(config.settings.defaultPreset || config.presets[0]?.id || "");
  const [offset, setOffset] = useState(0);
  const [selected, setSelected] = useState<Set<number>>(new Set());
  const [allMatching, setAllMatching] = useState(false);
  const videoLibraries = (libraries.data ?? []).filter((l) => ["movies", "shows", "anime", "videos"].includes(l.type));

  const query = {
    libraryId: filters.libraryId,
    type: filters.type,
    minSizeGb: filters.minSizeGb,
    minBitrateMbps: filters.minBitrateMbps,
    minGbPerHour: filters.minGbPerHour,
    resolution: filters.resolution,
    codecs: filters.codecs.length ? filters.codecs.join(",") : undefined,
    hdr: filters.hdr,
    optimized: filters.optimized,
    skipped: filters.skipped,
    presetId,
    sort: filters.sort,
    offset,
    limit: PAGE,
  };
  const files = useQuery({
    queryKey: ["optimize", "files", query],
    queryFn: () => unwrap(api.GET("/optimize/files", { params: { query } })),
    placeholderData: (prev) => prev,
  });
  const update = (patch: Partial<Filters>) => {
    setFilters((f) => ({ ...f, ...patch }));
    setOffset(0);
    setSelected(new Set());
    setAllMatching(false);
  };
  const queue = useMutation({
    mutationFn: () => {
      const filter = {
        libraryId: filters.libraryId,
        type: filters.type,
        minSizeGb: filters.minSizeGb,
        minBitrateMbps: filters.minBitrateMbps,
        minGbPerHour: filters.minGbPerHour,
        resolution: filters.resolution,
        codecs: filters.codecs.length ? filters.codecs : undefined,
        hdr: filters.hdr,
        optimized: filters.optimized,
        skipped: filters.skipped,
      };
      return unwrap(api.POST("/optimize/jobs", { body: allMatching ? { presetId, filter } : { presetId, fileIds: [...selected] } }));
    },
    onSuccess: (r) => {
      toast(
        r.skipped
          ? tn("Queued {count} file ({skipped} already queued or not available).", "Queued {count} files ({skipped} already queued or not available).", r.queued, { skipped: r.skipped })
          : tn("Queued {count} file.", "Queued {count} files.", r.queued),
      );
      setSelected(new Set());
      setAllMatching(false);
      qc.invalidateQueries({ queryKey: ["optimize"] });
      if (r.queued > 0) onQueued();
    },
    onError: (e) => toast(e.message, { tone: "error" }),
  });

  const page = files.data;
  const total = page?.total ?? 0;
  const count = allMatching ? total : selected.size;
  const pageIds = page?.items.map((f) => f.fileId) ?? [];
  const pageAllSelected = pageIds.length > 0 && pageIds.every((id) => allMatching || selected.has(id));
  const toggle = (id: number) => {
    if (allMatching) {
      // Switch to an explicit selection of this page minus the row.
      setAllMatching(false);
      setSelected(new Set(pageIds.filter((x) => x !== id)));
      return;
    }
    setSelected((s) => {
      const n = new Set(s);
      if (n.has(id)) n.delete(id);
      else n.add(id);
      return n;
    });
  };
  const togglePage = () => {
    if (pageAllSelected) {
      setAllMatching(false);
      setSelected((s) => new Set([...s].filter((id) => !pageIds.includes(id))));
    } else setSelected((s) => new Set([...s, ...pageIds]));
  };

  return (
    <div className="space-y-4">
      <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
        <Field label={t("Library")}>
          {(id) => (
            <Select id={id} value={filters.libraryId ?? ""} onChange={(e) => update({ libraryId: e.target.value ? Number(e.target.value) : undefined })}>
              <option value="">{t("All video libraries")}</option>
              {videoLibraries.map((l) => (
                <option key={l.id} value={l.id}>
                  {l.name}
                </option>
              ))}
            </Select>
          )}
        </Field>
        <Field label={t("Type")}>
          {(id) => (
            <Select id={id} value={filters.type ?? ""} onChange={(e) => update({ type: (e.target.value || undefined) as Filters["type"] })}>
              <option value="">{t("Movies and episodes")}</option>
              <option value="movie">{t("Movies")}</option>
              <option value="episode">{t("Episodes")}</option>
            </Select>
          )}
        </Field>
        <Field label={t("At least (GB)")}>
          {(id) => (
            <Input id={id} type="number" min={0} step="any" value={filters.minSizeGb ?? ""} placeholder={t("Any size")} onChange={(e) => update({ minSizeGb: numberOrUndefined(e.target.value) })} />
          )}
        </Field>
        <Field label={t("Bitrate at least (Mb/s)")}>
          {(id) => (
            <Input
              id={id}
              type="number"
              min={0}
              step="any"
              value={filters.minBitrateMbps ?? ""}
              placeholder={t("Any bitrate")}
              onChange={(e) => update({ minBitrateMbps: numberOrUndefined(e.target.value) })}
            />
          )}
        </Field>
        <Field label={t("At least (GB per hour)")}>
          {(id) => (
            <Input
              id={id}
              type="number"
              min={0}
              step="any"
              value={filters.minGbPerHour ?? ""}
              placeholder={t("Any")}
              onChange={(e) => update({ minGbPerHour: numberOrUndefined(e.target.value) })}
            />
          )}
        </Field>
        <Field label={t("Resolution")}>
          {(id) => (
            <Select id={id} value={filters.resolution ?? ""} onChange={(e) => update({ resolution: (e.target.value ? Number(e.target.value) : undefined) as Filters["resolution"] })}>
              <option value="">{t("Any")}</option>
              <option value="2160">4K (2160p)</option>
              <option value="1080">1080p</option>
              <option value="720">720p</option>
              <option value="480">SD</option>
            </Select>
          )}
        </Field>
        <Field label="HDR">
          {(id) => (
            <Select id={id} value={filters.hdr ?? ""} onChange={(e) => update({ hdr: (e.target.value || undefined) as Filters["hdr"] })}>
              <option value="">{t("HDR and SDR")}</option>
              <option value="yes">{t("Only HDR")}</option>
              <option value="no">{t("Only SDR")}</option>
            </Select>
          )}
        </Field>
        <Field label={t("Optimized before")} help={t("Not optimized or queued yet: what's still to do. Optimized files can be queued again, e.g. with a smaller preset.")}>
          {(id) => (
            <Select id={id} value={filters.optimized ?? ""} onChange={(e) => update({ optimized: (e.target.value || undefined) as Filters["optimized"] })}>
              <option value="">{t("Any")}</option>
              <option value="no">{t("Not optimized or queued yet")}</option>
              <option value="yes">{t("Already optimized (re-optimize)")}</option>
            </Select>
          )}
        </Field>
        <Field label={t("Skipped")} help={t("Files the optimizer looked at and skipped as not worth converting (the result would barely be smaller).")}>
          {(id) => (
            <Select id={id} value={filters.skipped ?? ""} onChange={(e) => update({ skipped: (e.target.value || undefined) as Filters["skipped"] })}>
              <option value="">{t("Any")}</option>
              <option value="no">{t("Hide skipped files")}</option>
              <option value="yes">{t("Only skipped files")}</option>
            </Select>
          )}
        </Field>
        <Field label={t("Preset")} help={t("For the estimates and for queueing.")}>
          {(id) => (
            <Select id={id} value={presetId} onChange={(e) => setPresetId(e.target.value)}>
              {config.presets.map((p) => (
                <option key={p.id} value={p.id}>
                  {p.name}
                </option>
              ))}
            </Select>
          )}
        </Field>
        <Field label={t("Sort")}>
          {(id) => (
            <Select id={id} value={filters.sort} onChange={(e) => update({ sort: e.target.value as Filters["sort"] })}>
              <option value="size">{t("Biggest first")}</option>
              <option value="savings">{t("Most to save first")}</option>
              <option value="bitrate">{t("Highest bitrate first")}</option>
              <option value="perHour">{t("Most GB per hour first")}</option>
              <option value="title">{t("Title")}</option>
            </Select>
          )}
        </Field>
      </div>
      <div className="flex flex-wrap items-center gap-2" role="group" aria-label={t("Video codecs")}>
        <span className="text-sm text-muted">{t("Codecs:")}</span>
        {Object.entries(codecLabels).map(([c, label]) => {
          const on = filters.codecs.includes(c);
          return (
            <button
              key={c}
              aria-pressed={on}
              onClick={() => update({ codecs: on ? filters.codecs.filter((x) => x !== c) : [...filters.codecs, c] })}
              className={clsx("rounded-full border px-3 py-1 text-xs", on ? "border-accent bg-accent/15 text-accent" : "border-border text-muted hover:text-text")}
            >
              {label}
            </button>
          );
        })}
        <span className="text-xs text-faint">{t("Older codecs (MPEG-2, VC-1, H.264) shrink the most.")}</span>
      </div>

      {files.isError && <Alert tone="error">{files.error.message}</Alert>}
      {page && (
        <div className="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-border bg-surface-2 px-4 py-3">
          <p className="text-sm" data-testid="large-files-totals">
            {page.totalSize > page.estimatedSize
              ? tr("<b>{files}</b>, {size}, about {after} after<s> (saves about {saved})</s>", {
                  b: (s) => <span className="font-medium">{s}</span>,
                  s: (s) => <span className="text-success">{s}</span>,
                  files: tn("{count} file", "{count} files", total),
                  size: size(page.totalSize),
                  after: size(page.estimatedSize),
                  saved: size(page.totalSize - page.estimatedSize),
                })
              : tr("<b>{files}</b>, {size}, about {after} after", {
                  b: (s) => <span className="font-medium">{s}</span>,
                  files: tn("{count} file", "{count} files", total),
                  size: size(page.totalSize),
                  after: size(page.estimatedSize),
                })}
          </p>
          <div className="flex flex-wrap items-center gap-2">
            {total > 0 && !allMatching && (
              <Button size="sm" variant="ghost" onClick={() => setAllMatching(true)}>
                {tn("Select all {count} matching", "Select all {count} matching", total)}
              </Button>
            )}
            {count > 0 && (
              <Button
                size="sm"
                variant="ghost"
                onClick={() => {
                  setSelected(new Set());
                  setAllMatching(false);
                }}
              >
                {t("Clear selection")}
              </Button>
            )}
            <Button size="sm" variant="primary" disabled={count === 0} loading={queue.isPending} onClick={() => queue.mutate()}>
              {tn("Queue {count} file", "Queue {count} files", count)}
            </Button>
          </div>
        </div>
      )}
      {files.isPending && <Spinner />}
      {page && page.items.length === 0 && <p className="text-muted">{t("No files match these filters.")}</p>}
      {page && page.items.length > 0 && (
        <div className="overflow-x-auto rounded-lg border border-border bg-surface">
          <table className="w-full min-w-[760px] text-sm" aria-label={t("Large files")}>
            <thead className="border-b border-border text-left text-xs text-muted">
              <tr>
                <th className="w-10 px-3 py-2">
                  <input type="checkbox" aria-label={t("Select this page")} checked={pageAllSelected} onChange={togglePage} />
                </th>
                <th className="px-3 py-2 font-medium">{t("Title")}</th>
                <th className="px-3 py-2 text-right font-medium">{t("Size")}</th>
                <th className="px-3 py-2 font-medium">{t("Video")}</th>
                <th className="px-3 py-2 text-right font-medium">{t("Bitrate")}</th>
                <th className="px-3 py-2 text-right font-medium">{t("Length")}</th>
                <th className="px-3 py-2 text-right font-medium">{t("After (about)")}</th>
              </tr>
            </thead>
            <tbody className="divide-y divide-border">
              {page.items.map((f) => (
                <FileRow key={f.fileId} file={f} checked={allMatching || selected.has(f.fileId)} onToggle={() => toggle(f.fileId)} />
              ))}
            </tbody>
          </table>
        </div>
      )}
      {total > PAGE && (
        <div className="flex items-center justify-between text-sm">
          <Button size="sm" variant="ghost" disabled={offset === 0} onClick={() => setOffset(Math.max(0, offset - PAGE))}>
            {t("Previous")}
          </Button>
          <span className="text-muted">
            {t("{from}–{to} of {total}", { from: offset + 1, to: Math.min(total, offset + PAGE), total })}
          </span>
          <Button size="sm" variant="ghost" disabled={offset + PAGE >= total} onClick={() => setOffset(offset + PAGE)}>
            {t("Next")}
          </Button>
        </div>
      )}
    </div>
  );
}

function FileRow({ file: f, checked, onToggle }: { file: LargeFile; checked: boolean; onToggle: () => void }) {
  const saving = f.size > 0 ? Math.round(((f.size - f.estimatedSize) / f.size) * 100) : 0;
  return (
    <tr className={clsx(checked && "bg-accent/5")} data-testid={`large-file-${f.fileId}`}>
      <td className="px-3 py-2 align-top">
        <input type="checkbox" aria-label={t("Select {title}", { title: f.title })} checked={checked} onChange={onToggle} />
      </td>
      <td className="max-w-[22rem] px-3 py-2 align-top">
        <Link to="/item/$itemId" params={{ itemId: String(f.itemId) }} className="block truncate font-medium hover:underline">
          {f.title}
        </Link>
        <div className="truncate text-xs text-faint" title={f.path}>
          {f.subtitle}
          {f.subtitle ? " · " : ""}
          {f.path.split("/").pop()}
        </div>
        {f.jobState && (
          <div className="mt-0.5">
            <StateBadge state={f.jobState} />
          </div>
        )}
      </td>
      <td className="px-3 py-2 text-right align-top tabular-nums">
        {size(f.size)}
        {f.durationMs > 0 && <div className="text-xs whitespace-nowrap text-faint">{(f.size / 1e9 / (f.durationMs / 3_600_000)).toFixed(1)} GB/h</div>}
      </td>
      <td className="px-3 py-2 align-top whitespace-nowrap">
        {resolutionLabel(f.width, f.height)} · {codecLabels[f.videoCodec] ?? f.videoCodec}
        {f.hdr && <span className="ml-1 text-xs text-accent">{f.hdr === "dolby_vision" ? "DV" : f.hdr.toUpperCase()}</span>}
      </td>
      <td className="px-3 py-2 text-right align-top tabular-nums whitespace-nowrap">{f.bitrateKbps ? `${(f.bitrateKbps / 1000).toFixed(1)} Mb/s` : "—"}</td>
      <td className="px-3 py-2 text-right align-top whitespace-nowrap">{duration(f.durationMs)}</td>
      <td className="px-3 py-2 text-right align-top tabular-nums whitespace-nowrap">
        {size(f.estimatedSize)}
        {saving > 0 && <div className="text-xs text-success">−{saving}%</div>}
      </td>
    </tr>
  );
}

// ---------- Queue and history ----------

function JobsTab({ config, history }: { config: OptimizeConfig; history: boolean }) {
  const qc = useQueryClient();
  const [offset, setOffset] = useState(0);
  const [reoptPreset, setReoptPreset] = useState(config.settings.defaultPreset || config.presets[0]?.id || "");
  const key = ["optimize", "jobs", history ? "history" : "queue", offset];
  const jobs = useQuery({
    queryKey: key,
    queryFn: () => unwrap(api.GET("/optimize/jobs", { params: { query: { view: history ? "history" : "queue", offset, limit: PAGE } } })),
    refetchInterval: (q) => (q.state.data?.items.some((j) => j.state === "running" || j.state === "verifying" || j.state === "queued") ? 2000 : false),
  });
  const refresh = () => qc.invalidateQueries({ queryKey: ["optimize"] });
  const action = useMutation({
    mutationFn: ({ job, act }: { job: Job; act: "cancel" | "retry" | "restore" }) =>
      unwrap(api.POST("/optimize/jobs/{jobId}/{action}", { params: { path: { jobId: job.id, action: act } } })),
    onSuccess: (_d, { job, act }) => {
      if (act === "restore") toast(t("The original of “{title}” is back.", { title: job.title }));
      refresh();
    },
    onError: (e) => toast(e.message, { tone: "error" }),
  });
  const reoptimize = useMutation({
    mutationFn: (job: Job) => unwrap(api.POST("/optimize/jobs", { body: { presetId: reoptPreset, fileIds: job.fileId ? [job.fileId] : [] } })),
    onSuccess: (r, job) => {
      toast(r.queued ? t("“{title}” is queued to be optimized again.", { title: job.title }) : t("“{title}” is already queued or no longer in the library.", { title: job.title }));
      refresh();
    },
    onError: (e) => toast(e.message, { tone: "error" }),
  });
  const clear = useMutation({
    mutationFn: () => unwrap(api.POST("/optimize/jobs/clear")),
    onSuccess: refresh,
    onError: (e) => toast(e.message, { tone: "error" }),
  });
  const pause = useMutation({
    mutationFn: (paused: boolean) => unwrap(api.PUT("/optimize/settings", { body: { ...config.settings, paused } })),
    onSuccess: (c) => {
      qc.setQueryData(configQuery.queryKey, c);
      refresh();
    },
    onError: (e) => toast(e.message, { tone: "error" }),
  });
  const purge = useMutation({
    mutationFn: () => unwrap(api.POST("/optimize/originals/delete")),
    onSuccess: (r) => {
      toast(tn("Deleted {count} original, freeing {size}.", "Deleted {count} originals, freeing {size}.", r.deleted, { size: size(r.freedBytes) }));
      refresh();
    },
    onError: (e) => toast(e.message, { tone: "error" }),
  });
  const page = jobs.data;
  const total = page?.total ?? 0;
  // Fixing, ignoring or clearing can empty the last page: step back to the new last page.
  if (page && offset > 0 && offset >= total) setOffset(Math.max(0, Math.ceil(total / PAGE) - 1) * PAGE);
  const kept = page?.keptOriginals ?? 0;
  return (
    <div className="space-y-4">
      {page && (
        <div className="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-border bg-surface-2 px-4 py-3">
          <p className="text-sm" data-testid="optimize-saved">
            {page.optimized > 0 ? (
              <>
                {tr("<s>{size} saved</s> by {files}", {
                  s: (s) => <span className="font-medium text-success">{s}</span>,
                  size: size(page.savedBytes),
                  files: tn("{count} optimized file", "{count} optimized files", page.optimized),
                })}
              </>
            ) : (
              <span className="text-muted">{t("Nothing optimized yet.")}</span>
            )}
            {!history && page.paused && <span className="ml-2 text-muted">· {page.paused}</span>}
          </p>
          {history && page.optimized > 0 && (
            <label className="flex items-center gap-2 text-sm text-muted">
              {t("Re-optimize with")}
              <Select value={reoptPreset} onChange={(e) => setReoptPreset(e.target.value)} aria-label={t("Preset for re-optimizing")}>
                {config.presets.map((p) => (
                  <option key={p.id} value={p.id}>
                    {p.name}
                  </option>
                ))}
              </Select>
            </label>
          )}
          {history && kept > 0 && (
            <Button
              size="sm"
              variant="danger"
              loading={purge.isPending}
              onClick={() =>
                window.confirm(
                  tn(
                    "Delete the {count} original kept in the media trash? They can't be restored afterwards.",
                    "Delete the {count} originals kept in the media trash? They can't be restored afterwards.",
                    kept,
                  ),
                ) && purge.mutate()
              }
            >
              {tn("Delete kept originals ({count} file, {size})", "Delete kept originals ({count} files, {size})", kept, { size: size(page?.keptOriginalsBytes ?? 0) })}
            </Button>
          )}
          {!history && (
            <div className="flex flex-wrap gap-2">
              <Button size="sm" variant="secondary" loading={pause.isPending} onClick={() => pause.mutate(!config.settings.paused)}>
                {config.settings.paused ? <Play className="size-4" /> : <Pause className="size-4" />}
                {config.settings.paused ? t("Resume queue") : t("Pause queue")}
              </Button>
              <Button size="sm" variant="ghost" loading={clear.isPending} onClick={() => clear.mutate()}>
                {t("Clear finished")}
              </Button>
            </div>
          )}
        </div>
      )}
      {jobs.isPending && <Spinner />}
      {jobs.isError && <Alert tone="error">{jobs.error.message}</Alert>}
      {page?.items.length === 0 && <p className="text-muted">{history ? t("No optimized files yet.") : t("The queue is empty. Pick files in Files and queue them.")}</p>}
      <ul className="divide-y divide-border rounded-lg border border-border bg-surface" aria-label={history ? t("Optimized files") : t("Optimizer queue")}>
        {page?.items.map((j) => (
          <JobRow
            key={j.id}
            job={j}
            busy={(action.isPending && action.variables?.job.id === j.id) || (reoptimize.isPending && reoptimize.variables?.id === j.id)}
            onAction={(act) => action.mutate({ job: j, act })}
            onReoptimize={history && j.state === "done" && j.fileId ? () => reoptimize.mutate(j) : undefined}
          />
        ))}
      </ul>
      {total > PAGE && (
        <div className="flex items-center justify-between text-sm">
          <Button size="sm" variant="ghost" disabled={offset === 0} onClick={() => setOffset(Math.max(0, offset - PAGE))}>
            {t("Previous")}
          </Button>
          <span className="text-muted">
            {t("{from}–{to} of {total}", { from: offset + 1, to: Math.min(total, offset + PAGE), total })}
          </span>
          <Button size="sm" variant="ghost" disabled={offset + PAGE >= total} onClick={() => setOffset(offset + PAGE)}>
            {t("Next")}
          </Button>
        </div>
      )}
    </div>
  );
}

function JobRow({
  job: j,
  busy,
  onAction,
  onReoptimize,
}: {
  job: Job;
  busy: boolean;
  onAction: (a: "cancel" | "retry" | "restore") => void;
  onReoptimize?: () => void;
}) {
  const active = j.state === "running" || j.state === "verifying";
  const saved = j.beforeSize - j.afterSize;
  return (
    <li className="space-y-1.5 p-3" data-testid={`optimize-job-${j.id}`}>
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div className="min-w-0 flex-1">
          <div className="flex items-center gap-2">
            {j.itemId ? (
              <Link to="/item/$itemId" params={{ itemId: String(j.itemId) }} className="truncate font-medium hover:underline">
                {j.title}
              </Link>
            ) : (
              <span className="truncate font-medium">{j.title}</span>
            )}
            <StateBadge state={j.state} />
          </div>
          <div className="truncate text-xs text-faint" title={j.path}>
            {j.presetName} · {j.path.split("/").pop()}
          </div>
        </div>
        <div className="flex flex-wrap gap-1">
          {(j.state === "queued" || j.state === "running" || (j.state === "verifying" && !!j.paused)) && (
            <Button size="sm" variant="ghost" disabled={busy} onClick={() => onAction("cancel")}>
              <Ban className="size-4" /> {t("Cancel")}
            </Button>
          )}
          {(j.state === "failed" || j.state === "cancelled" || j.state === "skipped") && (
            <Button size="sm" variant="ghost" disabled={busy} onClick={() => onAction("retry")}>
              <RotateCcw className="size-4" /> {t("Retry")}
            </Button>
          )}
          {onReoptimize && (
            <Button size="sm" variant="ghost" disabled={busy} onClick={onReoptimize}>
              <RotateCcw className="size-4" /> {t("Re-optimize")}
            </Button>
          )}
          {j.canRestore && (
            <Button size="sm" variant="ghost" disabled={busy} onClick={() => onAction("restore")}>
              <Undo2 className="size-4" /> {t("Restore original")}
            </Button>
          )}
        </div>
      </div>
      {active && (
        <>
          <div className="h-1.5 overflow-hidden rounded-full bg-surface-3">
            <div className={clsx("h-full bg-accent", j.state === "verifying" && "animate-pulse")} style={{ width: `${Math.round(j.progress * 100)}%` }} />
          </div>
          <div className="text-xs text-muted">
            {j.state === "verifying"
              ? j.paused || t("Checking the new file…")
              : [
                  `${Math.round(j.progress * 100)}%`,
                  j.encoder && { nvenc: "NVIDIA GPU", qsv: "Quick Sync", vaapi: "VA-API", software: "CPU" }[j.encoder],
                  j.fps ? `${Math.round(j.fps)} fps` : "",
                  j.speed ? t("{speed}× real time", { speed: j.speed.toFixed(1) }) : "",
                  j.etaSeconds ? eta(j.etaSeconds) : "",
                  j.paused,
                ]
                  .filter(Boolean)
                  .join(" · ")}
          </div>
        </>
      )}
      {j.state === "queued" && j.paused && <div className="text-xs text-muted">{j.paused}</div>}
      <div className="text-xs text-muted">
        {size(j.beforeSize)}
        {j.afterSize > 0 && (
          <>
            {" → "}
            {size(j.afterSize)}
          </>
        )}
        {(j.state === "done" || j.state === "restored") && saved > 0 && (
          <span className={clsx("ml-1", j.state === "done" ? "text-success" : "text-faint line-through")}>{t("Optimized: saved {size}", { size: size(saved) })}</span>
        )}
        {j.state === "done" && !j.canRestore && (
          <span className="ml-1 text-faint">{j.originalDeleted ? `· ${t("Original deleted")}` : `· ${t("the original has left the media trash")}`}</span>
        )}
      </div>
      {j.error && <div className={clsx("text-xs", j.state === "failed" ? "text-danger" : "text-muted")}>{j.error}</div>}
    </li>
  );
}

// ---------- Settings and presets ----------

const presetSummary = (p: Preset) =>
  [
    p.maxHeight ? `${p.maxHeight === 2160 ? "4K" : `${p.maxHeight}p`}` : t("Same resolution"),
    { hevc: "HEVC", h264: "H.264", av1: "AV1" }[p.codec],
    p.videoKbps ? `${(p.videoKbps / 1000).toFixed(1)} Mb/s` : { high: t("high quality"), balanced: t("balanced quality"), small: t("small quality") }[p.quality],
    p.maxGbPerHour ? t("at most {size} GB per hour", { size: p.maxGbPerHour }) : "",
    { copy: t("audio copied"), default: t("default audio track only"), aac_stereo: t("AAC stereo"), aac_51: t("AAC up to 5.1") }[p.audio],
    p.hdr === "tonemap" ? t("HDR to SDR") : t("HDR kept"),
  ]
    .filter(Boolean)
    .join(" · ");

function SettingsTab({ config }: { config: OptimizeConfig }) {
  const qc = useQueryClient();
  const [draft, setDraft] = useState<OptimizeSettings>(config.settings);
  const [editing, setEditing] = useState<Preset | null>(null);
  // Pausing belongs to the queue (Pause queue / Resume queue), not to this form: saving never
  // brings back a paused state from when the form was opened.
  const dirty = useMemo(() => JSON.stringify({ ...draft, paused: false }) !== JSON.stringify({ ...config.settings, paused: false }), [draft, config.settings]);
  const save = useMutation({
    mutationFn: (s: OptimizeSettings) => {
      const current = qc.getQueryData<OptimizeConfig>(configQuery.queryKey);
      return unwrap(api.PUT("/optimize/settings", { body: { ...s, paused: current?.settings.paused ?? s.paused } }));
    },
    onSuccess: (c) => {
      qc.setQueryData(configQuery.queryKey, c);
      setDraft(c.settings);
      toast(t("Saved."));
    },
    onError: (e) => toast(e.message, { tone: "error" }),
  });
  const builtIn = config.presets.filter((p) => p.builtIn);
  const all = [...builtIn, ...draft.presets];
  const savePreset = (p: Preset) => {
    const exists = draft.presets.some((x) => x.id === p.id);
    setDraft({ ...draft, presets: exists ? draft.presets.map((x) => (x.id === p.id ? p : x)) : [...draft.presets, p] });
    setEditing(null);
  };
  return (
    <div className="space-y-6">
      <section className="space-y-4 rounded-lg border border-border bg-surface p-5">
        <h3 className="font-semibold">{t("Queue")}</h3>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label={t("Files at once")} help={t("Each one uses a GPU encoder session or CPU time.")}>
            {(id) => (
              <Select id={id} value={draft.concurrency} onChange={(e) => setDraft({ ...draft, concurrency: Number(e.target.value) })}>
                {[1, 2, 3, 4].map((n) => (
                  <option key={n} value={n}>
                    {n}
                  </option>
                ))}
              </Select>
            )}
          </Field>
          <Field label={t("Keep the new file when it's at least … smaller")} help={t("Otherwise it's thrown away and the original kept.")}>
            {(id) => (
              <Select id={id} value={draft.minSavingsPercent} onChange={(e) => setDraft({ ...draft, minSavingsPercent: Number(e.target.value) })}>
                {[5, 10, 15, 20, 25, 30, 40, 50].map((n) => (
                  <option key={n} value={n}>
                    {n}%
                  </option>
                ))}
              </Select>
            )}
          </Field>
          <Field label={t("Default preset")}>
            {(id) => (
              <Select id={id} value={draft.defaultPreset} onChange={(e) => setDraft({ ...draft, defaultPreset: e.target.value })}>
                {all.map((p) => (
                  <option key={p.id} value={p.id}>
                    {p.name}
                  </option>
                ))}
              </Select>
            )}
          </Field>
        </div>
        <Toggle
          label={t("Pause while anyone is watching")}
          help={t("Encoding stops where it is while anything plays and carries on about 15 seconds after. Playback always comes first on the GPU either way.")}
          checked={draft.pauseWhileWatching}
          onChange={(v) => setDraft({ ...draft, pauseWhileWatching: v })}
        />
        <Toggle
          label={t("Only during the maintenance window")}
          help={tr("Queued files only convert inside the maintenance window, set in <link>Scheduled Tasks</link>.", {
            link: (s) => (
              <Link to="/settings/$section" params={{ section: "scheduled-tasks" }} className="underline">
                {s}
              </Link>
            ),
          })}
          checked={draft.windowOnly}
          onChange={(v) => setDraft({ ...draft, windowOnly: v })}
        />
        <Toggle
          label={t("Keep originals in the media trash")}
          help={t("On: each original goes to the media trash once its new file is in place, and can be restored until the media trash is emptied (every night, in Scheduled Tasks). Off frees the space at once, and saving it off also deletes originals kept earlier; originals can't be restored. Either way the original is only touched after the new file has been checked.")}
          checked={!!draft.keepOriginals}
          onChange={(v) => setDraft({ ...draft, keepOriginals: v })}
        />
      </section>

      <section className="space-y-3 rounded-lg border border-border bg-surface p-5">
        <div className="flex items-center justify-between gap-3">
          <h3 className="font-semibold">{t("Presets")}</h3>
          <Button size="sm" variant="secondary" onClick={() => setEditing(newPreset())}>
            <Plus className="size-4" /> {t("New preset")}
          </Button>
        </div>
        <p className="text-sm text-muted">
          {t("Files are encoded on the NVIDIA GPU when there is one, then Quick Sync or VA-API (AMD), then the CPU.")}
        </p>
        <ul className="divide-y divide-border rounded-md border border-border" aria-label={t("Presets")}>
          {all.map((p) => (
            <li key={p.id} className="flex items-center gap-3 px-3 py-2">
              <div className="min-w-0 flex-1">
                <div className="text-sm font-medium">
                  {p.name} {p.builtIn && <Badge>{t("Built in")}</Badge>}
                </div>
                <div className="text-xs text-muted">{presetSummary(p)}</div>
              </div>
              {!p.builtIn && (
                <>
                  <Button size="sm" variant="ghost" aria-label={t("Edit {name}", { name: p.name })} onClick={() => setEditing(p)}>
                    <Pencil className="size-4" />
                  </Button>
                  <Button
                    size="sm"
                    variant="ghost"
                    aria-label={t("Delete {name}", { name: p.name })}
                    onClick={() =>
                      setDraft({
                        ...draft,
                        presets: draft.presets.filter((x) => x.id !== p.id),
                        defaultPreset: draft.defaultPreset === p.id ? (builtIn[0]?.id ?? "") : draft.defaultPreset,
                      })
                    }
                  >
                    <Trash2 className="size-4" />
                  </Button>
                </>
              )}
            </li>
          ))}
        </ul>
      </section>

      <div className="flex justify-end gap-2">
        <Button variant="ghost" disabled={!dirty} onClick={() => setDraft(config.settings)}>
          {t("Discard")}
        </Button>
        <Button variant="primary" disabled={!dirty} loading={save.isPending} onClick={() => save.mutate(draft)}>
          {t("Save")}
        </Button>
      </div>
      {editing && <PresetDialog preset={editing} av1={config.av1Available} onSave={savePreset} onClose={() => setEditing(null)} />}
    </div>
  );
}

function randomId() {
  const b = crypto.getRandomValues(new Uint8Array(6));
  return "custom-" + Array.from(b, (x) => x.toString(16).padStart(2, "0")).join("");
}

function newPreset(): Preset {
  return { id: randomId(), name: "", maxHeight: 1080, codec: "hevc", quality: "balanced", videoKbps: 0, audio: "copy", hdr: "keep" };
}

function PresetDialog({ preset, av1, onSave, onClose }: { preset: Preset; av1: boolean; onSave: (p: Preset) => void; onClose: () => void }) {
  const [p, setP] = useState<Preset>(preset);
  const [useBitrate, setUseBitrate] = useState(!!preset.videoKbps);
  const set = (patch: Partial<Preset>) => setP((x) => ({ ...x, ...patch }));
  const [maxSize, setMaxSize] = useState(preset.maxGbPerHour ? String(preset.maxGbPerHour) : "");
  const maxGbPerHour = maxSize.trim() === "" ? 0 : Number(maxSize);
  const maxSizeOK = maxGbPerHour === 0 || (Number.isFinite(maxGbPerHour) && maxGbPerHour >= 0.25 && maxGbPerHour <= 100);
  const valid = p.name.trim() !== "" && (!useBitrate || (p.videoKbps ?? 0) > 0) && maxSizeOK;
  return (
    <Dialog
      open
      onClose={onClose}
      title={preset.name ? t("Edit “{name}”", { name: preset.name }) : t("New preset")}
      footer={
        <>
          <Button variant="ghost" onClick={onClose}>
            {t("Cancel")}
          </Button>
          <Button variant="primary" disabled={!valid} onClick={() => onSave({ ...p, name: p.name.trim(), videoKbps: useBitrate ? p.videoKbps : 0, maxGbPerHour: maxGbPerHour || undefined })}>
            {t("Done")}
          </Button>
        </>
      }
    >
      <div className="space-y-4">
        <Field label={t("Name")}>{(id) => <Input id={id} value={p.name} onChange={(e) => set({ name: e.target.value })} placeholder={t("e.g. Kids' shows 720p")} />}</Field>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label={t("Resolution")} help={t("Never upscaled.")}>
            {(id) => (
              <Select id={id} value={p.maxHeight} onChange={(e) => set({ maxHeight: Number(e.target.value) as Preset["maxHeight"] })}>
                <option value={0}>{t("Keep")}</option>
                <option value={2160}>4K (2160p)</option>
                <option value={1080}>1080p</option>
                <option value={720}>720p</option>
                <option value={480}>480p</option>
              </Select>
            )}
          </Field>
          <Field label={t("Codec")}>
            {(id) => (
              <Select id={id} value={p.codec} onChange={(e) => set({ codec: e.target.value as Preset["codec"] })}>
                <option value="hevc">HEVC (H.265)</option>
                <option value="h264">{t("H.264 (plays everywhere, bigger)")}</option>
                {(av1 || p.codec === "av1") && <option value="av1">{t("AV1 (smallest, slow without a recent GPU)")}</option>}
              </Select>
            )}
          </Field>
          <Field label={t("Video")}>
            {(id) => (
              <Select id={id} value={useBitrate ? "bitrate" : p.quality} onChange={(e) => (e.target.value === "bitrate" ? setUseBitrate(true) : (setUseBitrate(false), set({ quality: e.target.value as Preset["quality"] })))}>
                <option value="high">{t("High quality")}</option>
                <option value="balanced">{t("Balanced")}</option>
                <option value="small">{t("Small")}</option>
                <option value="bitrate">{t("Target bitrate…")}</option>
              </Select>
            )}
          </Field>
          {useBitrate && (
            <Field label={t("Video bitrate (Mb/s)")}>
              {(id) => (
                <Input
                  id={id}
                  type="number"
                  min={0.3}
                  max={100}
                  step="0.1"
                  value={p.videoKbps ? p.videoKbps / 1000 : ""}
                  onChange={(e) => set({ videoKbps: Math.round(Number(e.target.value) * 1000) || 0 })}
                />
              )}
            </Field>
          )}
          <Field
            label={t("Maximum size per hour (GB)")}
            help={t("Optional. At 5, a 2-hour film is at most 10 GB and a 45-minute episode 3.75 GB. Each file's video bitrate is capped so it fits with its audio and subtitles; files that need less stay smaller. Pair it with AAC audio: copied lossless tracks take 1.5–2 GB an hour.")}
            error={maxSizeOK ? undefined : t("0.25–100 GB per hour, or empty for no limit")}
          >
            {(id) => <Input id={id} type="number" min={0.25} max={100} step="0.25" value={maxSize} placeholder={t("No limit")} onChange={(e) => setMaxSize(e.target.value)} />}
          </Field>
          <Field label={t("Audio")}>
            {(id) => (
              <Select id={id} value={p.audio} onChange={(e) => set({ audio: e.target.value as Preset["audio"] })}>
                <option value="copy">{t("Copy every track")}</option>
                <option value="aac_stereo">{t("AAC stereo")}</option>
                <option value="aac_51">{t("AAC up to 5.1")}</option>
              </Select>
            )}
          </Field>
          <Field label="HDR" help={t("HDR is kept only in HEVC or AV1.")}>
            {(id) => (
              <Select id={id} value={p.hdr} onChange={(e) => set({ hdr: e.target.value as Preset["hdr"] })}>
                <option value="keep">{t("Keep HDR (10-bit)")}</option>
                <option value="tonemap">{t("Convert to SDR")}</option>
              </Select>
            )}
          </Field>
        </div>
      </div>
    </Dialog>
  );
}
