import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Link } from "@tanstack/react-router";
import { clsx } from "clsx";
import { ArrowLeft, ChevronRight, EyeOff, ExternalLink, RefreshCw, Search, Subtitles, Wrench, X } from "lucide-react";
import { useState } from "react";
import { api, unwrap } from "@/api/client";
import type { FileRepair, HealthCheck, HealthIssue, ItemDetail, ItemSummary } from "@/api/types";
import { Alert, Button, Spinner } from "@/components/ui";
import { toast } from "@/components/Toast";
import { locale, t, tk, tn, tr } from "@/i18n";
import { FixMatchDialog } from "../browse/ItemActions";
import { Poster } from "../browse/Poster";
import { BazarrDialog } from "../player/Bazarr";
import { DuplicateCompare } from "./DuplicateCompare";
import { LargeFilesEntry, LargeFilesTool } from "./LargeFiles";

const PAGE = 50;

const severityStyle: Record<HealthCheck["severity"], { dot: string; border: string; label: string }> = {
  error: { dot: "bg-danger", border: "border-l-danger", label: tk("Problem") },
  warning: { dot: "bg-accent", border: "border-l-accent", label: tk("Warning") },
  info: { dot: "bg-chart-1", border: "border-l-chart-1", label: tk("Info") },
};

const healthQuery = {
  queryKey: ["library-health"],
  queryFn: () => unwrap(api.GET("/library-health")),
};

/** Library Health (ADM-11): checks for problems in the libraries, and a way to fix or ignore each one. */
export function LibraryHealthSettings() {
  const checks = useQuery({ ...healthQuery, refetchInterval: (q) => (q.state.data?.some((c) => (c.repairing ?? 0) > 0) ? 5000 : false) });
  // A title's page links to a check with #check-<id>.
  const [openId, setOpenId] = useState<string | null>(() => (window.location.hash.startsWith("#check-") ? window.location.hash.slice(7) : null));
  // Alerts about failed conversions link to #large-files.
  const [largeFiles, setLargeFiles] = useState(() => window.location.hash === "#large-files");
  const open = checks.data?.find((c) => c.id === openId);
  if (largeFiles) return <LargeFilesTool onBack={() => setLargeFiles(false)} />;
  if (open) return <CheckIssues check={open} onBack={() => setOpenId(null)} />;
  if (checks.isPending) return <Spinner />;
  if (checks.isError) return <Alert tone="error">{checks.error.message}</Alert>;
  return (
    <div className="space-y-6">
      <ul className="space-y-2" aria-label={t("Health checks")}>
        {checks.data.map((c) => {
          const sev = severityStyle[c.severity];
          const available = c.available !== false;
          const clean = available && c.count === 0;
          return (
            <li key={c.id}>
              <button
                disabled={!available || clean}
                onClick={() => setOpenId(c.id)}
                aria-label={available ? `${c.title}: ${c.count}` : t("{title}: unavailable", { title: c.title })}
                className={clsx(
                  "flex w-full items-center gap-4 rounded-lg border border-l-4 border-border bg-surface px-4 py-3 text-left enabled:hover:bg-surface-2",
                  available && !clean ? sev.border : "border-l-border",
                  !available && "opacity-50",
                )}
              >
                <span className={clsx("size-2.5 shrink-0 rounded-full", available && !clean ? sev.dot : "bg-success")} title={t(sev.label)} aria-hidden />
                <span className="min-w-0 flex-1">
                  <span className="block font-medium">{c.title}</span>
                  <span className="block text-sm text-muted">{c.description}</span>
                  {!available && <span className="mt-0.5 block text-xs text-faint">{t("Unavailable on this server.")}</span>}
                  {!!c.repairing && <span className="mt-0.5 block text-xs text-accent">{t("Repairing {count}…", { count: c.repairing })}</span>}
                </span>
                {available && (
                  <span className={clsx("text-lg font-semibold tabular-nums", clean ? "text-success" : "text-text")} data-testid={`health-count-${c.id}`}>
                    {c.count.toLocaleString(locale())}
                  </span>
                )}
                {available && !clean && <ChevronRight className="size-5 text-faint" aria-hidden />}
              </button>
            </li>
          );
        })}
      </ul>
      <section className="space-y-2" aria-label={t("Tools")}>
        <h3 className="text-sm font-medium text-muted">{t("Tools")}</h3>
        <LargeFilesEntry onOpen={() => setLargeFiles(true)} />
        <TrashLastEmptied />
      </section>
    </div>
  );
}

/** When the media trash (.marquee-trash in library folders) was last emptied, and what that
 * freed: the nightly "Empty media trash" task. */
function TrashLastEmptied() {
  const tasks = useQuery({ queryKey: ["tasks"], queryFn: () => unwrap(api.GET("/tasks")), retry: false });
  const task = tasks.data?.find((x) => x.id === "empty-trash");
  if (!task) return null;
  const run = task.lastRun;
  const when = run?.finishedAt ?? run?.startedAt;
  const state =
    run?.status === "running"
      ? t("being emptied now")
      : when
        ? `${t("last emptied {date}", { date: new Date(when).toLocaleString(locale()) })}${run?.message ? ` · ${run.message}` : ""}`
        : t("not emptied yet");
  return (
    <p className="px-1 text-sm text-muted">
      {tr("Media trash: {state} · {schedule} (<link>Scheduled Tasks</link>)", {
        state,
        schedule: task.enabled === false ? t("emptying is turned off") : t("emptied every night"),
        link: (x) => (
          <Link to="/settings/$section" params={{ section: "scheduled-tasks" }} className="underline">
            {x}
          </Link>
        ),
      })}
    </p>
  );
}

function issueSubtitle(it: ItemSummary) {
  if (it.type === "episode") return `${it.grandparentTitle ?? ""} · ${it.parentTitle ?? ""} · ${t("E{episode}", { episode: it.index ?? "" })}`;
  if (it.type === "album") return it.artistCredit ?? it.parentTitle ?? "";
  return it.year ? String(it.year) : it.type;
}

function CheckIssues({ check, onBack }: { check: HealthCheck; onBack: () => void }) {
  const qc = useQueryClient();
  const [offset, setOffset] = useState(0);
  const [bazarrFor, setBazarrFor] = useState<ItemSummary | null>(null);
  const [matching, setMatching] = useState<ItemDetail | null>(null);
  const key = ["library-health", check.id, offset];
  const issues = useQuery({
    queryKey: key,
    queryFn: () => unwrap(api.GET("/library-health/{checkId}", { params: { path: { checkId: check.id }, query: { offset, limit: PAGE } } })),
    // Repairs move on by themselves: follow them while any on this page is waiting or running.
    refetchInterval: (q) => (q.state.data?.items.some((i) => i.repair && i.repair.state !== "failed") ? 3000 : false),
  });
  const refreshAll = () => qc.invalidateQueries({ queryKey: ["library-health"] });
  const repair = useMutation({
    mutationFn: (fileIds: number[] | "all") =>
      unwrap(api.POST("/library-health/frameTiming/repairs", { body: fileIds === "all" ? { all: true } : { fileIds } })),
    onSuccess: (r, ids) => {
      if (ids === "all") toast(r.queued ? tn("{count} file queued for repair.", "{count} files queued for repair.", r.queued) : t("Every file that can be repaired is already queued."));
      refreshAll();
    },
    onError: (e) => toast(e.message, { tone: "error" }),
  });
  const cancelRepair = useMutation({
    mutationFn: (fileId: number) => unwrap(api.DELETE("/library-health/frameTiming/repairs/{fileId}", { params: { path: { fileId } } })),
    onSettled: refreshAll,
    onError: (e) => toast(e.message, { tone: "error" }),
  });
  const unignore = useMutation({
    mutationFn: (itemId: number) => unwrap(api.DELETE("/library-health/{checkId}/ignored/{itemId}", { params: { path: { checkId: check.id, itemId } } })),
    onSettled: refreshAll,
    onError: (e) => toast(e.message, { tone: "error" }),
  });
  const ignore = useMutation({
    mutationFn: (it: ItemSummary) => unwrap(api.PUT("/library-health/{checkId}/ignored/{itemId}", { params: { path: { checkId: check.id, itemId: it.id } } })),
    onSuccess: (_d, it) => {
      toast(t("“{title}” is ignored for {check}.", { title: it.title, check: check.title.toLowerCase() }), { action: { label: t("Undo"), onClick: () => unignore.mutate(it.id) } });
      refreshAll();
    },
    onError: (e) => toast(e.message, { tone: "error" }),
  });
  const refresh = useMutation({
    mutationFn: (it: ItemSummary) => unwrap(api.POST("/items/{itemId}/refresh", { params: { path: { itemId: it.id } } })),
    onSuccess: (_d, it) => {
      toast(t("Refreshed “{title}”.", { title: it.title }));
      refreshAll();
      qc.invalidateQueries({ queryKey: ["items", it.id] });
    },
    onError: (e) => toast(e.message, { tone: "error" }),
  });
  const openMatch = useMutation({
    mutationFn: (it: ItemSummary) => unwrap(api.GET("/items/{itemId}", { params: { path: { itemId: it.id } } })),
    onSuccess: setMatching,
    onError: (e) => toast(e.message, { tone: "error" }),
  });
  const page = issues.data;
  const total = page?.total ?? 0;
  // Fixing, ignoring or clearing can empty the last page: step back to the new last page.
  if (page && offset > 0 && offset >= total) setOffset(Math.max(0, Math.ceil(total / PAGE) - 1) * PAGE);
  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center gap-3">
        <Button variant="ghost" size="sm" onClick={onBack}>
          <ArrowLeft className="size-4" /> {t("All checks")}
        </Button>
        <h2 className="text-lg font-semibold">{check.title}</h2>
        {page && <span className="text-sm text-muted">{tn("{count} found", "{count} found", total)}</span>}
        {check.repairable && total > 0 && (
          <Button size="sm" className="ml-auto" onClick={() => repair.mutate("all")} disabled={repair.isPending}>
            <Wrench className="size-4" /> {t("Repair all")}
          </Button>
        )}
      </div>
      <p className="text-sm text-muted">{check.description}</p>
      {!!check.repairing && (
        <p className="text-sm text-accent" role="status">
          {tn(
            "{count} repair waiting or running, two at a time. Each takes a few minutes for a film.",
            "{count} repairs waiting or running, two at a time. Each takes a few minutes for a film.",
            check.repairing,
          )}
        </p>
      )}
      {issues.isPending && <Spinner />}
      {issues.isError && <Alert tone="error">{issues.error.message}</Alert>}
      {page?.items.length === 0 && <p className="text-muted">{t("Nothing to fix here.")}</p>}
      <ul className="divide-y divide-border rounded-lg border border-border bg-surface" aria-label={t("Issues")}>
        {page?.items.map((iss) => (
          <IssueRow
            key={`${iss.item.id}-${iss.fileId ?? 0}`}
            issue={iss}
            checkId={check.id}
            busy={(refresh.isPending && refresh.variables?.id === iss.item.id) || (ignore.isPending && ignore.variables?.id === iss.item.id)}
            onRefresh={() => refresh.mutate(iss.item)}
            onIgnore={() => ignore.mutate(iss.item)}
            onFixMatch={() => openMatch.mutate(iss.item)}
            onBazarr={() => setBazarrFor(iss.item)}
            onRepair={() => iss.fileId && repair.mutate([iss.fileId])}
            onCancelRepair={() => iss.fileId && cancelRepair.mutate(iss.fileId)}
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
      {bazarrFor && (
        <BazarrDialog
          itemId={bazarrFor.id}
          title={bazarrFor.title}
          onClose={() => {
            setBazarrFor(null);
            refreshAll();
          }}
        />
      )}
      {matching && (
        <FixMatchDialog
          item={matching}
          onClose={() => {
            setMatching(null);
            refreshAll();
          }}
        />
      )}
    </div>
  );
}

function IssueRow({
  issue,
  checkId,
  busy,
  onRefresh,
  onIgnore,
  onFixMatch,
  onBazarr,
  onRepair,
  onCancelRepair,
}: {
  issue: HealthIssue;
  checkId: HealthCheck["id"];
  busy: boolean;
  onRefresh: () => void;
  onIgnore: () => void;
  onFixMatch: () => void;
  onBazarr: () => void;
  onRepair: () => void;
  onCancelRepair: () => void;
}) {
  const it = issue.item;
  const matchable = it.type === "movie" || it.type === "show";
  const square = it.type === "album" || it.type === "artist" || it.type === "track";
  const compare = checkId === "duplicates" && !!issue.files?.length;
  return (
    <li className="flex gap-4 p-3" data-testid={`issue-${it.id}`}>
      <div className={clsx("shrink-0", square ? "w-14" : "w-12")}>
        <Poster item={it} shape={square ? "square" : "poster"} width={56} compact />
      </div>
      <div className="min-w-0 flex-1 space-y-0.5">
        <div className="truncate font-medium">{it.title}</div>
        <div className="truncate text-xs text-faint">{issueSubtitle(it)}</div>
        <div className="text-sm text-text/90">{issue.detail}</div>
        {issue.path && !compare && (
          <div className="truncate font-mono text-[11px] text-faint" title={issue.path}>
            {issue.path}
          </div>
        )}
        {!!issue.related?.length && (
          <div className="text-xs text-muted">
            {t("Other copies:")}{" "}
            {issue.related.map((r, i) => (
              <span key={r.id}>
                {i > 0 && ", "}
                <Link to="/item/$itemId" params={{ itemId: String(r.id) }} className="text-text hover:underline">
                  {r.title}
                  {r.year ? ` (${r.year})` : ""}
                </Link>
              </span>
            ))}
          </div>
        )}
        {compare && <DuplicateCompare files={issue.files!} />}
        {issue.repair && <RepairStatus repair={issue.repair} />}
        {checkId === "frameTiming" && !issue.repairable && (
          <div className="text-xs text-muted">{t("Only MP4 and MOV files can be repaired; this one is converted while playing.")}</div>
        )}
        <div className="flex flex-wrap gap-1 pt-1.5">
          <Link to="/item/$itemId" params={{ itemId: String(it.id) }} className="inline-flex h-8 items-center gap-1.5 rounded-md px-2.5 text-sm text-muted hover:bg-surface-2 hover:text-text">
            <ExternalLink className="size-4" /> {t("Open")}
          </Link>
          {issue.repairable && (!issue.repair || issue.repair.state === "failed") && (
            <Button size="sm" variant="ghost" onClick={onRepair} aria-label={t("Repair {title}", { title: it.title })}>
              <Wrench className="size-4" /> {issue.repair ? t("Try again") : t("Repair")}
            </Button>
          )}
          {issue.repair && issue.repair.state !== "running" && (
            <Button size="sm" variant="ghost" onClick={onCancelRepair}>
              <X className="size-4" /> {issue.repair.state === "failed" ? t("Dismiss") : t("Cancel repair")}
            </Button>
          )}
          {checkId === "missingSubtitles" && (
            <Button size="sm" variant="ghost" onClick={onBazarr}>
              <Subtitles className="size-4" /> {t("Download with Bazarr")}
            </Button>
          )}
          {matchable && (
            <Button size="sm" variant="ghost" onClick={onFixMatch}>
              <Search className="size-4" /> {t("Fix match")}
            </Button>
          )}
          <Button size="sm" variant="ghost" onClick={onRefresh} disabled={busy}>
            <RefreshCw className="size-4" /> {t("Refresh metadata")}
          </Button>
          <Button size="sm" variant="ghost" onClick={onIgnore} disabled={busy} aria-label={t("Ignore {title}", { title: it.title })}>
            <EyeOff className="size-4" /> {t("Ignore")}
          </Button>
        </div>
      </div>
    </li>
  );
}

/** A file's repair: waiting, running (with its progress) or failed (with why). */
function RepairStatus({ repair }: { repair: FileRepair }) {
  if (repair.state === "failed") return <div className="text-sm text-danger">{t("Repair failed: {error}", { error: repair.error || t("unknown error") })}</div>;
  if (repair.state === "queued") return <div className="text-sm text-accent">{t("Waiting to be repaired")}</div>;
  const pct = Math.round(repair.progress * 100);
  return (
    <div className="flex max-w-sm items-center gap-2 text-sm text-accent" role="status">
      <span>{t("Repairing… {percent}%", { percent: pct })}</span>
      <span className="h-1.5 flex-1 overflow-hidden rounded-full bg-surface-2" aria-hidden>
        <span className="block h-full rounded-full bg-accent transition-[width]" style={{ width: `${pct}%` }} />
      </span>
    </div>
  );
}
