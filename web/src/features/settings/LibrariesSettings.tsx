import { useQuery } from "@tanstack/react-query";
import { Folder, Pencil, Plus, RefreshCw, Square, Trash2, TriangleAlert } from "lucide-react";
import { useState, type ReactNode } from "react";
import { manageLibrariesQuery, useCancelScan, useDeleteLibrary, useRemoveMissingTitles, useScanAll, useScanLibrary } from "@/api/queries";
import type { Library } from "@/api/types";
import { libraryIcons } from "@/app/Shell";
import { toast } from "@/components/Toast";
import { Alert, Button, Card, Dialog, Field, Input, Spinner, StringListEditor, Toggle } from "@/components/ui";
import { locale, t, tk, tn, tr } from "@/i18n";
import { LibraryDialog } from "./LibraryDialog";
import { SaveBar } from "./SaveBar";
import { useSectionDraft } from "./useSectionDraft";

const typeLabels: Record<Library["type"], string> = { movies: tk("Movies"), shows: tk("TV Shows"), anime: tk("Anime"), music: tk("Music"), videos: tk("Other Videos"), photos: tk("Photos") };

/** Text from tn() with {name} left unfilled, and an element where it was. */
function withName(text: string, name: ReactNode) {
  const [before, after] = text.split("{name}");
  return (
    <>
      {before}
      {name}
      {after}
    </>
  );
}

function ScanStatus({ lib }: { lib: Library }) {
  const p = lib.scanProgress;
  if (lib.scanStatus === "queued") return <div className="mt-2 text-xs text-accent">{t("Waiting to scan…")}</div>;
  if (lib.scanStatus === "scanning") {
    const pct = p && p.total > 0 ? Math.round((p.done / p.total) * 100) : null;
    const label =
      p?.phase === "walking"
        ? t("Finding files…")
        : p?.phase === "cleanup"
          ? t("Finishing up…")
          : p?.phase === "metadata"
            ? t("Getting metadata {done} of {total}", { done: p.done, total: p.total })
            : t("Scanning {done} of {total}", { done: p?.done ?? 0, total: p?.total ?? 0 });
    return (
      <div className="mt-2 space-y-1">
        <div className="flex justify-between text-xs text-accent">
          <span>{label}</span>
          {pct !== null && <span>{pct}%</span>}
        </div>
        <div className="h-1.5 overflow-hidden rounded-full bg-surface-3" role="progressbar" aria-valuenow={pct ?? undefined} aria-valuemin={0} aria-valuemax={100}>
          <div className={pct === null ? "h-full w-1/3 animate-pulse bg-accent" : "h-full bg-accent transition-all"} style={pct === null ? undefined : { width: `${pct}%` }} />
        </div>
        {p?.current && <div className="truncate text-xs text-faint">{p.current}</div>}
      </div>
    );
  }
  return (
    <div className="mt-1 text-xs text-faint">
      {tn("{count} item", "{count} items", lib.itemCount)} · {lib.lastScannedAt ? t("Scanned {date}", { date: new Date(lib.lastScannedAt).toLocaleString(locale()) }) : t("Not scanned yet")}
      {lib.lastScanError && <div className="text-danger">{t("Last scan failed: {error}", { error: lib.lastScanError })}</div>}
      {lib.lastScanResult && !lib.lastScanError && <div>{lib.lastScanResult}</div>}
    </div>
  );
}

export function LibrariesSettings() {
  const libraries = useQuery(manageLibrariesQuery);
  const del = useDeleteLibrary();
  const scan = useScanLibrary();
  const cancel = useCancelScan();
  const scanAll = useScanAll();
  const [dialog, setDialog] = useState<{ library?: Library; key: number } | null>(null);
  const [confirmDelete, setConfirmDelete] = useState<Library | null>(null);
  const removeMissing = useRemoveMissingTitles();
  const [confirmRemove, setConfirmRemove] = useState<Library | null>(null);
  const scanning = useSectionDraft("library");

  return (
    <div className="space-y-6">
      <Card
        title={t("Libraries")}
        actions={
          <div className="flex flex-wrap gap-2">
            {!!libraries.data?.length && (
              <Button size="sm" variant="ghost" onClick={() => scanAll.mutate()} loading={scanAll.isPending}>
                <RefreshCw className="size-4" /> {t("Scan all")}
              </Button>
            )}
            <Button variant="primary" size="sm" onClick={() => setDialog({ key: Date.now() })}>
              <Plus className="size-4" /> {t("Add library")}
            </Button>
          </div>
        }
      >
        {libraries.isPending && <Spinner />}
        {libraries.isError && <Alert tone="error">{libraries.error.message}</Alert>}
        {libraries.data?.length === 0 && <p className="text-sm text-muted">{t("No libraries yet. Add one to get started.")}</p>}
        <ul className="-my-2 divide-y divide-border">
          {libraries.data?.map((lib) => {
            const Icon = libraryIcons[lib.type];
            return (
              <li key={lib.id} className="flex items-start gap-4 py-4">
                <div className="flex size-10 shrink-0 items-center justify-center rounded-md bg-surface-3">
                  <Icon className="size-5 text-accent" aria-hidden />
                </div>
                <div className="min-w-0 flex-1">
                  <div className="flex flex-wrap items-baseline gap-x-2">
                    <span className="min-w-0 font-medium break-words">{lib.name}</span>
                    <span className="text-xs text-faint">{t(typeLabels[lib.type])}</span>
                  </div>
                  {lib.recordings && <div className="mt-0.5 text-xs text-accent">{t("Live TV recordings, shown only under Live TV")}</div>}
                  <ul className="mt-1 space-y-0.5">
                    {lib.paths.map((p) => (
                      <li key={p} className="flex items-center gap-1.5 truncate font-mono text-xs text-muted">
                        <Folder className="size-3 shrink-0" aria-hidden /> {p}
                      </li>
                    ))}
                  </ul>
                  <ScanStatus lib={lib} />
                  {!!lib.unreadablePaths?.length && (
                    <div role="alert" className="mt-1 flex items-start gap-1.5 text-xs text-danger">
                      <TriangleAlert className="mt-px size-3.5 shrink-0" aria-hidden />
                      <span>
                        {tr("Can't be read: <x>{paths}</x>. Its titles are kept until the folder can be read again. Check that the drive is mounted and that Marquee may read it.", {
                          x: (s) => <span className="font-mono">{s}</span>,
                          paths: lib.unreadablePaths.join(", "),
                        })}
                      </span>
                    </div>
                  )}
                  {!!lib.missingCount && lib.scanStatus === "idle" && (
                    <div className="mt-1 flex flex-wrap items-center gap-x-2 text-xs text-muted">
                      <span>{tn("{count} title with files gone", "{count} titles with files gone", lib.missingCount)}</span>
                      <button
                        type="button"
                        className="text-accent hover:underline"
                        onClick={() => {
                          removeMissing.reset();
                          setConfirmRemove(lib);
                        }}
                      >
                        {t("Remove missing titles")}
                      </button>
                    </div>
                  )}
                </div>
                <div className="flex shrink-0 gap-1">
                  {lib.scanStatus === "idle" ? (
                    <Button size="sm" variant="ghost" aria-label={t("Scan {name}", { name: lib.name })} title={t("Scan library files")} onClick={() => scan.mutate(lib.id)}>
                      <RefreshCw className="size-4" />
                    </Button>
                  ) : (
                    <Button size="sm" variant="ghost" aria-label={t("Stop scanning {name}", { name: lib.name })} title={t("Stop scan")} onClick={() => cancel.mutate(lib.id)}>
                      <Square className="size-4" />
                    </Button>
                  )}
                  <Button size="sm" variant="ghost" aria-label={t("Edit {name}", { name: lib.name })} onClick={() => setDialog({ library: lib, key: Date.now() })}>
                    <Pencil className="size-4" />
                  </Button>
                  <Button size="sm" variant="ghost" aria-label={t("Delete {name}", { name: lib.name })} onClick={() => setConfirmDelete(lib)}>
                    <Trash2 className="size-4" />
                  </Button>
                </div>
              </li>
            );
          })}
        </ul>
      </Card>

      {scanning.draft && (
        <>
          <Card title={t("Scanning")} description={t("Applies to all libraries.")}>
            <Toggle label={t("Scan automatically when files change")} help={t("Watches library folders and picks up new, renamed and deleted files within seconds.")} checked={!!scanning.draft.watchFilesystem} onChange={(v) => scanning.update({ watchFilesystem: v })} />
            <Toggle label={t("Scan all libraries when the server starts")} checked={!!scanning.draft.scanOnStartup} onChange={(v) => scanning.update({ scanOnStartup: v })} />
            <Toggle
              label={t("Find intros and credits")}
              help={t("Compares the audio of episodes in each season, in the maintenance window, so Skip Intro and Skip Credits work on new episodes. Markers imported from Plex are kept.")}
              checked={!!scanning.draft.detectIntros}
              onChange={(v) => scanning.update({ detectIntros: v })}
            />
            <Toggle
              label={t("Make seek previews")}
              help={t("Thumbnails shown while seeking through videos, made in the maintenance window. Uses roughly 3–7 MB per movie; a large library takes a few nights.")}
              checked={!!scanning.draft.trickplay}
              onChange={(v) => scanning.update({ trickplay: v })}
            />
            <Field label={t("Mark as watched after (%)")} help={t("Progress past this point counts as watched.")}>
              {(id) => <Input id={id} type="number" min={50} max={100} value={scanning.draft!.watchedThresholdPercent ?? 90} onChange={(e) => scanning.update({ watchedThresholdPercent: Number(e.target.value) })} />}
            </Field>
            <Field label={t("Ignore files matching")} help={t("Temporary and partial downloads are skipped. Patterns use * and ? wildcards.")}>
              {() => <StringListEditor values={scanning.draft!.ignorePatterns ?? []} onChange={(v) => scanning.update({ ignorePatterns: v })} placeholder="*_staging.*" addLabel={t("Add pattern")} />}
            </Field>
            <Field label={t("Folders the folder picker can browse")} help={t("Paths inside the Marquee container (e.g. /media).")}>
              {() => <StringListEditor values={scanning.draft!.browseRoots ?? []} onChange={(v) => scanning.update({ browseRoots: v })} placeholder="/media" addLabel={t("Add folder")} />}
            </Field>
          </Card>
          <Card title={t("Media files")}>
            <Toggle
              label={t("Allow deleting media files")}
              help={t("Lets admins delete media files from Library Health, and titles from their pages. Deleted files are moved to a .marquee-trash folder in their library folder and removed for good by the nightly Empty media trash task.")}
              checked={!!scanning.draft.allowMediaDeletion}
              onChange={(v) => scanning.update({ allowMediaDeletion: v })}
            />
          </Card>
          <SaveBar dirty={scanning.dirty} saving={scanning.saving} error={scanning.error} savedAt={scanning.savedAt} onSave={scanning.save} onReset={scanning.reset} />
        </>
      )}

      {dialog && <LibraryDialog key={dialog.key} open library={dialog.library} onClose={() => setDialog(null)} />}

      <Dialog
        open={!!confirmRemove}
        onClose={() => setConfirmRemove(null)}
        title={t("Remove missing titles?")}
        footer={
          <>
            <Button variant="ghost" onClick={() => setConfirmRemove(null)}>
              {t("Cancel")}
            </Button>
            <Button
              variant="danger"
              loading={removeMissing.isPending}
              onClick={() =>
                confirmRemove &&
                removeMissing.mutate(confirmRemove.id, {
                  onSuccess: (r) => {
                    setConfirmRemove(null);
                    toast(tn("Removed {count} title.", "Removed {count} titles.", r.removed));
                  },
                })
              }
            >
              {t("Remove")}
            </Button>
          </>
        }
      >
        <p className="text-sm text-muted">
          {withName(
            tn(
              "{count} title in {name} whose files are gone will be removed, with their watch history. Files on a drive that's offline are left alone.",
              "{count} titles in {name} whose files are gone will be removed, with their watch history. Files on a drive that's offline are left alone.",
              confirmRemove?.missingCount ?? 0,
            ),
            <strong className="text-text">{confirmRemove?.name}</strong>,
          )}
        </p>
        {removeMissing.isError && (
          <div className="mt-3">
            <Alert tone="error">{removeMissing.error.message}</Alert>
          </div>
        )}
      </Dialog>

      <Dialog
        open={!!confirmDelete}
        onClose={() => setConfirmDelete(null)}
        title={t("Delete library?")}
        footer={
          <>
            <Button variant="ghost" onClick={() => setConfirmDelete(null)}>
              {t("Cancel")}
            </Button>
            <Button
              variant="danger"
              loading={del.isPending}
              onClick={() => confirmDelete && del.mutate(confirmDelete.id, { onSuccess: () => setConfirmDelete(null) })}
            >
              {t("Delete library")}
            </Button>
          </>
        }
      >
        <p className="text-sm text-muted">
          {tr("<b>{name}</b> and its metadata, artwork and watch history will be removed from Marquee. Your media files are not touched.", {
            b: (s) => <strong className="text-text">{s}</strong>,
            name: confirmDelete?.name,
          })}
        </p>
        {del.isError && (
          <div className="mt-3">
            <Alert tone="error">{del.error.message}</Alert>
          </div>
        )}
      </Dialog>
    </div>
  );
}
