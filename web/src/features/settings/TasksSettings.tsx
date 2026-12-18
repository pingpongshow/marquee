import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Download, PackageOpen, Play, RotateCcw, Save, Trash2 } from "lucide-react";
import { clsx } from "clsx";
import { useState } from "react";
import { api, session, unwrap } from "@/api/client";
import { settingsQuery, useUpdateSettings } from "@/api/queries";
import type { Backup } from "@/api/types";
import type { components } from "@/api/schema.gen";
import { Alert, Badge, Button, Card, Dialog, Field, Input, Spinner } from "@/components/ui";
import { toast } from "@/components/Toast";
import { locale, t, tk } from "@/i18n";
import { timeAgo } from "@/lib/time";
import { formatBytes } from "../browse/format";
import { SaveBar } from "./SaveBar";
import { useSectionDraft } from "./useSectionDraft";

const kindLabel: Record<Backup["kind"], string> = { scheduled: tk("Daily"), manual: tk("Manual"), "pre-migration": tk("Before upgrade"), "pre-restore": tk("Before restore") };

/** Waits for the server to come back after a restart, then reloads the page. False when it
 * hasn't come back after about a minute. */
export async function waitForRestart(): Promise<boolean> {
  await new Promise((r) => setTimeout(r, 2000));
  for (let i = 0; i < 60; i++) {
    try {
      const r = await fetch("/api/v1/system/health", { cache: "no-store" });
      if (r.ok) {
        window.location.reload();
        return true;
      }
    } catch {
      /* still restarting */
    }
    await new Promise((r) => setTimeout(r, 1000));
  }
  return false;
}

const notBack = tk("The server hasn't come back yet. Check that its container is running, then reload this page.");

function MaintenanceWindow() {
  // Backup retention has its own field in the Database backups card, so this only saves the window.
  const s = useSectionDraft("tasks", (d) => ({ maintenanceWindowStart: d.maintenanceWindowStart, maintenanceWindowHours: d.maintenanceWindowHours }));
  if (!s.draft) return <Spinner />;
  return (
    <>
      <Card title={t("Maintenance")} description={t("Heavy jobs (metadata refresh, thumbnail and intro detection, backups) run inside this window.")}>
        <div className="grid gap-5 sm:grid-cols-2">
          <Field label={t("Window starts at")}>
            {(id) => <Input id={id} type="time" value={s.draft!.maintenanceWindowStart ?? "03:00"} onChange={(e) => s.update({ maintenanceWindowStart: e.target.value })} />}
          </Field>
          <Field label={t("Window length (hours)")}>
            {(id) => <Input id={id} type="number" min={1} max={12} value={s.draft!.maintenanceWindowHours ?? 4} onChange={(e) => s.update({ maintenanceWindowHours: Number(e.target.value) })} />}
          </Field>
        </div>
      </Card>
      <SaveBar dirty={s.dirty} saving={s.saving} error={s.error} savedAt={s.savedAt} onSave={s.save} onReset={s.reset} />
    </>
  );
}

function Tasks() {
  const qc = useQueryClient();
  const tasks = useQuery({
    queryKey: ["tasks"],
    queryFn: () => unwrap(api.GET("/tasks")),
    refetchInterval: (q) => (q.state.data?.some((task) => task.running) ? 1500 : 15_000),
  });
  const run = useMutation({
    mutationFn: (taskId: string) => unwrap(api.POST("/tasks/{taskId}/run", { params: { path: { taskId } } })),
    onSettled: () => {
      qc.invalidateQueries({ queryKey: ["tasks"] });
      qc.invalidateQueries({ queryKey: ["backups"] });
    },
  });
  const toggle = useMutation({
    mutationFn: ({ taskId, enabled }: { taskId: string; enabled: boolean }) =>
      unwrap(api.PATCH("/tasks/{taskId}", { params: { path: { taskId } }, body: { enabled } })),
    onSettled: () => {
      qc.invalidateQueries({ queryKey: ["tasks"] });
      qc.invalidateQueries({ queryKey: settingsQuery.queryKey });
    },
  });
  return (
    <Card title={t("Tasks")} description={t("Maintenance jobs and when they last ran. A task that's off never runs by itself (on its schedule, or after scans and recordings); Run now still works.")}>
      {tasks.isPending && <Spinner />}
      {run.isError && <Alert tone="error">{run.error.message}</Alert>}
      {toggle.isError && <Alert tone="error">{toggle.error.message}</Alert>}
      <ul className="-my-2 divide-y divide-border">
        {tasks.data?.map((task) => {
          // While a switch is being flipped it shows where it's going.
          const enabled = toggle.isPending && toggle.variables.taskId === task.id ? toggle.variables.enabled : task.enabled !== false;
          return (
            <li key={task.id} className="flex flex-wrap items-center gap-4 py-3">
              <button
                type="button"
                role="switch"
                aria-checked={enabled}
                aria-label={enabled ? t("{name}: on", { name: task.name }) : t("{name}: off", { name: task.name })}
                title={enabled ? t("On: runs by itself. Turn off to stop that.") : t("Off: never runs by itself. Run now still works.")}
                onClick={() => toggle.mutate({ taskId: task.id, enabled: !enabled })}
                className={clsx("relative h-6 w-11 shrink-0 rounded-full transition-colors", enabled ? "bg-accent" : "bg-surface-3")}
              >
                <span className={clsx("absolute top-0.5 left-0.5 size-5 rounded-full bg-white shadow transition-transform", enabled && "translate-x-5")} />
              </button>
              {/* At least 14rem wide: on a phone Run now moves under the text rather than squeezing it. */}
              <div className={clsx("min-w-0 flex-1 basis-56 break-words", !enabled && "opacity-70")}>
                <div className="flex flex-wrap items-center gap-x-2 gap-y-1 font-medium">
                  {task.name}
                  {!enabled && <Badge>{t("Off")}</Badge>}
                  {task.running && <Badge tone="accent">{t("Running")}</Badge>}
                  {!task.running && task.lastRun?.status === "failed" && <Badge tone="danger">{t("Failed")}</Badge>}
                </div>
                <div className="text-sm text-muted">{task.description}</div>
                <div className="mt-0.5 text-xs break-words text-faint">
                  {enabled ? task.schedule : t("Off")} · {t("Last run {time}", { time: timeAgo(task.lastRun?.finishedAt ?? task.lastRun?.startedAt) })}
                  {task.lastRun?.message ? ` · ${task.lastRun.message}` : ""}
                </div>
              </div>
              <Button size="sm" disabled={task.running} loading={run.isPending && run.variables === task.id} onClick={() => run.mutate(task.id)}>
                <Play className="size-4" /> {t("Run now")}
              </Button>
            </li>
          );
        })}
      </ul>
    </Card>
  );
}

/** "Keep nightly backups for N days" with its own save (PATCH /settings {tasks:{backupRetention}}). */
function BackupRetention() {
  const settings = useQuery(settingsQuery);
  const update = useUpdateSettings();
  const server = settings.data?.tasks?.backupRetention ?? 7;
  const [text, setText] = useState<string | null>(null);
  const [saved, setSaved] = useState(false);
  const value = text ?? String(server);
  const n = Number(value);
  const valid = value.trim() !== "" && Number.isInteger(n) && n >= 1 && n <= 365;
  const dirty = valid ? n !== server : text !== null;
  const save = () => {
    if (!valid) return;
    update.mutate(
      { tasks: { backupRetention: n } },
      {
        onSuccess: () => {
          setText(null);
          setSaved(true);
        },
      },
    );
  };
  return (
    <form
      className="space-y-1.5"
      onSubmit={(e) => {
        e.preventDefault();
        save();
      }}
    >
      <label htmlFor="backup-retention" className="block text-sm font-medium text-text">
        {t("Keep nightly backups for")}
      </label>
      <div className="flex flex-wrap items-center gap-2">
        <Input
          id="backup-retention"
          type="number"
          inputMode="numeric"
          min={1}
          max={365}
          step={1}
          className="w-24"
          value={value}
          aria-invalid={!valid}
          onChange={(e) => {
            setText(e.target.value);
            setSaved(false);
          }}
        />
        <span className="text-sm text-muted">{t("days")}</span>
        <Button type="submit" size="sm" variant="primary" disabled={!dirty || !valid} loading={update.isPending}>
          {t("Save")}
        </Button>
        {saved && !dirty && (
          <span className="text-sm text-success" role="status">
            {t("Saved")}
          </span>
        )}
      </div>
      {!valid ? (
        <p className="text-sm text-danger">{t("Enter a whole number of days from 1 to 365.")}</p>
      ) : (
        <p className="text-sm text-muted">{t("Older nightly backups are deleted. The newest backup is always kept.")}</p>
      )}
      {update.isError && <Alert tone="error">{update.error.message}</Alert>}
    </form>
  );
}

function Backups() {
  const qc = useQueryClient();
  const backups = useQuery({ queryKey: ["backups"], queryFn: () => unwrap(api.GET("/backups")) });
  const [restoring, setRestoring] = useState<Backup | null>(null);
  const [deleting, setDeleting] = useState<Backup | null>(null);
  const [restarting, setRestarting] = useState<false | "waiting" | "stuck">(false);
  const create = useMutation({ mutationFn: () => unwrap(api.POST("/backups")), onSuccess: () => qc.invalidateQueries({ queryKey: ["backups"] }) });
  const del = useMutation({
    mutationFn: (name: string) => unwrap(api.DELETE("/backups/{name}", { params: { path: { name } } })),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["backups"] }),
  });
  const restore = useMutation({
    mutationFn: (name: string) => unwrap(api.POST("/backups/{name}/restore", { params: { path: { name } } })),
    onSuccess: () => {
      setRestarting("waiting");
      void waitForRestart().then((back) => !back && setRestarting("stuck"));
    },
  });
  // Downloads go through fetch so the auth header is sent, then save via a blob link.
  const download = async (name: string) => {
    let blob: Blob;
    try {
      const r = await fetch(`/api/v1/backups/${encodeURIComponent(name)}`, { headers: { Authorization: `Bearer ${session.token}` } });
      if (!r.ok) throw new Error(r.status === 404 ? t("That backup no longer exists.") : t("The server answered {status}.", { status: String(r.status) }));
      blob = await r.blob();
    } catch (e) {
      toast(t("Couldn't download the backup. {error}", { error: (e as Error).message }), { tone: "error" });
      return;
    }
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = name;
    a.click();
    setTimeout(() => URL.revokeObjectURL(url), 10_000);
  };
  return (
    <Card
      title={t("Database backups")}
      description={t("Copies of Marquee's database: libraries, users, watch history and settings. Media files aren't included.")}
      actions={
        <Button size="sm" variant="primary" loading={create.isPending} onClick={() => create.mutate()}>
          <Save className="size-4" /> {t("Back up now")}
        </Button>
      }
    >
      <BackupRetention />
      {restarting === "waiting" && <Alert tone="info">{t("Restoring the backup. The server is restarting; this page reloads when it's back.")}</Alert>}
      {restarting === "stuck" && <Alert tone="error">{t(notBack)}</Alert>}
      {(create.isError || del.isError || restore.isError) && <Alert tone="error">{(create.error ?? del.error ?? restore.error)?.message}</Alert>}
      {backups.isPending && <Spinner />}
      {backups.data?.length === 0 && <p className="text-sm text-muted">{t("No backups yet. One is taken every day in the maintenance window.")}</p>}
      <ul className="-my-2 divide-y divide-border">
        {backups.data?.map((b) => (
          <li key={b.name} className="flex flex-wrap items-center gap-x-3 gap-y-1 py-2.5">
            <div className="min-w-0 flex-1 basis-60">
              <div className="flex items-center gap-2 text-sm">
                <span className="font-medium">{new Date(b.createdAt).toLocaleString(locale())}</span>
                <Badge>{t(kindLabel[b.kind])}</Badge>
              </div>
              <div className="text-xs break-all text-faint">
                {b.name} · {formatBytes(b.size)}
              </div>
            </div>
            <Button size="sm" variant="ghost" onClick={() => void download(b.name)} aria-label={t("Download {name}", { name: b.name })}>
              <Download className="size-4" />
            </Button>
            <Button size="sm" variant="ghost" onClick={() => setRestoring(b)}>
              <RotateCcw className="size-4" /> {t("Restore")}
            </Button>
            <Button size="sm" variant="ghost" onClick={() => setDeleting(b)} aria-label={t("Delete {name}", { name: b.name })}>
              <Trash2 className="size-4" />
            </Button>
          </li>
        ))}
      </ul>
      <Dialog
        open={!!deleting}
        onClose={() => setDeleting(null)}
        title={t("Delete this backup?")}
        footer={
          <>
            <Button variant="ghost" onClick={() => setDeleting(null)}>
              {t("Cancel")}
            </Button>
            <Button
              variant="danger"
              loading={del.isPending}
              onClick={() => deleting && del.mutate(deleting.name, { onSuccess: () => setDeleting(null) })}
            >
              {t("Delete backup")}
            </Button>
          </>
        }
      >
        <p className="text-sm text-muted">
          {t("The backup from {date} ({name}) is deleted for good and can't be restored from afterwards.", {
            date: deleting ? new Date(deleting.createdAt).toLocaleString(locale()) : "",
            name: deleting?.name ?? "",
          })}
        </p>
        {del.isError && (
          <div className="mt-3">
            <Alert tone="error">{del.error.message}</Alert>
          </div>
        )}
      </Dialog>
      <Dialog
        open={!!restoring}
        onClose={() => setRestoring(null)}
        title={t("Restore this backup?")}
        footer={
          <>
            <Button variant="ghost" onClick={() => setRestoring(null)}>
              {t("Cancel")}
            </Button>
            <Button
              variant="danger"
              loading={restore.isPending}
              onClick={() => {
                if (restoring) restore.mutate(restoring.name);
                setRestoring(null);
              }}
            >
              {t("Restore and restart")}
            </Button>
          </>
        }
      >
        <p className="text-sm text-muted">
          {t("Marquee will restart and go back to the state from {date}. Anything that changed since then (watch history, playlists, settings) is lost. The current database is kept as a “Before restore” backup, so you can undo this.", {
            date: restoring ? new Date(restoring.createdAt).toLocaleString(locale()) : "",
          })}
        </p>
      </Dialog>
    </Card>
  );
}

export function ScheduledTasksSettings() {
  return (
    <div className="space-y-6">
      <MaintenanceWindow />
      <Tasks />
      <Backups />
      <Export />
    </div>
  );
}

type ExportPartId = components["schemas"]["ExportPartId"];

/** What each part of an export holds (ADM-3). */
export const exportParts: Record<ExportPartId, { label: string; help: string }> = {
  essentials: {
    label: tk("Essentials"),
    help: tk("The database (libraries, users, watch history, ratings, playlists and settings), downloaded subtitles, profile pictures, uploaded artwork and the custom background. Always included."),
  },
  artwork: { label: tk("Artwork"), help: tk("Posters, backdrops, thumbnails and other images. Downloaded or made again when left out.") },
  previews: { label: tk("Seek previews"), help: tk("Made again by the Make seek previews task, which can take many nights for a large library.") },
  fingerprints: { label: tk("Intro detection data"), help: tk("Made again as episodes are checked.") },
  caches: { label: tk("Other caches"), help: tk("Converted subtitles, lookup lists and In Town. Made again as needed.") },
  backups: { label: tk("Database backups"), help: tk("The backups listed above.") },
  logs: { label: tk("Logs"), help: tk("The server's logs.") },
};

/** An export of the server for moving it to a new install (ADM-3). */
function Export() {
  const options = useQuery({ queryKey: ["system", "export"], queryFn: () => unwrap(api.GET("/system/export")) });
  const [extra, setExtra] = useState<ExportPartId[]>([]);
  const create = useMutation({
    mutationFn: () => unwrap(api.POST("/system/export", { body: { parts: extra } })),
    // The browser downloads the file itself, straight to disk, however large it is.
    onSuccess: (link) => {
      const a = document.createElement("a");
      a.href = link.downloadUrl;
      a.download = "";
      a.click();
    },
  });
  const parts = options.data?.parts ?? [];
  const optional = parts.filter((p) => !p.required);
  const all = optional.length > 0 && optional.every((p) => extra.includes(p.id));
  const size = parts.filter((p) => p.required || extra.includes(p.id)).reduce((n, p) => n + p.size, 0);
  const toggle = (id: ExportPartId, on: boolean) => setExtra((x) => (on ? [...x.filter((y) => y !== id), id] : x.filter((y) => y !== id)));
  return (
    <Card
      title={t("Export for a new server")}
      description={t("One file with what a new Marquee server needs to carry on where this one is: restore it on the new server's setup screen. Media files aren't included; the new server needs them at the same paths inside its container.")}
    >
      {options.isPending && <Spinner />}
      {options.isError && <Alert tone="error">{options.error.message}</Alert>}
      {parts.length > 0 && (
        <div className="space-y-3">
          {parts.map((p) => (
            <label key={p.id} className="flex items-start gap-3 text-sm">
              <input
                type="checkbox"
                className="mt-1 accent-[var(--color-accent)]"
                checked={p.required || extra.includes(p.id)}
                disabled={p.required}
                onChange={(e) => toggle(p.id, e.target.checked)}
              />
              <span className="min-w-0 flex-1">
                <span className="font-medium">{t(exportParts[p.id].label)}</span> <span className="text-faint">· {formatBytes(p.size)}</span>
                <span className="block text-muted">{t(exportParts[p.id].help)}</span>
              </span>
            </label>
          ))}
          <div className="flex flex-wrap items-center gap-3 pt-1">
            <Button size="sm" variant="ghost" onClick={() => setExtra(all ? [] : optional.map((p) => p.id))}>
              {all ? t("Only what's needed") : t("Everything")}
            </Button>
            <span className="text-sm text-muted">{t("About {size} before compression", { size: formatBytes(size) })}</span>
          </div>
          <div>
            <Button variant="primary" loading={create.isPending} onClick={() => create.mutate()}>
              <PackageOpen className="size-4" /> {t("Download export")}
            </Button>
          </div>
          {create.isError && <Alert tone="error">{create.error.message}</Alert>}
          <p className="text-sm text-muted">{t("The file is made while it downloads, from a consistent copy of the database, so playback and the server carry on meanwhile. It holds your settings, including passwords and keys for connected services: keep it somewhere safe.")}</p>
        </div>
      )}
    </Card>
  );
}

export function RestartServer() {
  const [confirm, setConfirm] = useState(false);
  const [restarting, setRestarting] = useState<false | "waiting" | "stuck">(false);
  const restart = useMutation({
    mutationFn: () => unwrap(api.POST("/system/restart")),
    onSuccess: () => {
      setRestarting("waiting");
      void waitForRestart().then((back) => !back && setRestarting("stuck"));
    },
  });
  return (
    <Card title={t("Restart")} description={t("Stops all playback and restarts the server. Docker starts it again within a few seconds.")}>
      {restarting ? (
        restarting === "stuck" ? (
          <Alert tone="error">{t(notBack)}</Alert>
        ) : (
          <Alert tone="info">{t("Restarting… this page reloads when the server is back.")}</Alert>
        )
      ) : (
        <div>
          <Button onClick={() => setConfirm(true)} loading={restart.isPending}>
            <RotateCcw className="size-4" /> {t("Restart server")}
          </Button>
        </div>
      )}
      <Dialog
        open={confirm}
        onClose={() => setConfirm(false)}
        title={t("Restart the server?")}
        footer={
          <>
            <Button variant="ghost" onClick={() => setConfirm(false)}>
              {t("Cancel")}
            </Button>
            <Button
              variant="danger"
              onClick={() => {
                setConfirm(false);
                restart.mutate();
              }}
            >
              {t("Restart")}
            </Button>
          </>
        }
      >
        <p className="text-sm text-muted">{t("Anyone watching or listening will be interrupted.")}</p>
      </Dialog>
    </Card>
  );
}
