import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useNavigate } from "@tanstack/react-router";
import { Check, Disc3, History, Pencil, RefreshCw, Scissors, Search, Trash2 } from "lucide-react";
import { useEffect, useRef, useState, type FormEvent } from "react";
import { api, unwrap } from "@/api/client";
import { settingsQuery } from "@/api/queries";
import type { ItemDetail } from "@/api/types";
import { toast } from "@/components/Toast";
import { Alert, Button, Dialog, Input, Spinner } from "@/components/ui";
import { t, tn, tr } from "@/i18n";
import { EditMetadataDialog } from "./EditMetadata";
import { ItemFiles } from "./FileNames";
import { MoveTrackDialog, MusicMatchDialog } from "./MusicFixes";
import {
  canRemove,
  commercialsText,
  removeConfirm,
  restoreConfirm,
  useCommercials,
  useRemoveCommercials,
  useRestoreCommercials,
} from "../livetv/commercials";


function useItemUpdated() {
  const qc = useQueryClient();
  return (item: ItemDetail) => {
    qc.setQueryData(["items", item.id], item);
    qc.invalidateQueries({ queryKey: ["items"] });
    qc.invalidateQueries({ queryKey: ["libraries"] });
  };
}

export function FixMatchDialog({ item, onClose }: { item: ItemDetail; onClose: () => void }) {
  const updated = useItemUpdated();
  const [title, setTitle] = useState(item.title);
  const [year, setYear] = useState(item.year ? String(item.year) : "");
  const [query, setQuery] = useState({ title: item.title, year: item.year });
  const cands = useQuery({
    queryKey: ["match", item.id, query],
    queryFn: () => unwrap(api.GET("/items/{itemId}/match", { params: { path: { itemId: item.id }, query: { title: query.title, year: query.year } } })),
  });
  const apply = useMutation({
    mutationFn: (id: string) => unwrap(api.PUT("/items/{itemId}/match", { params: { path: { itemId: item.id } }, body: { provider: "tmdb", id } })),
    onSuccess: (it) => {
      updated(it);
      onClose();
    },
  });
  const search = (e: FormEvent) => {
    e.preventDefault();
    setQuery({ title: title.trim(), year: year ? Number(year) : undefined });
  };
  return (
    <Dialog open wide onClose={onClose} title={t("Fix match")}>
      <ItemFiles item={item} />
      <form onSubmit={search} className="mb-4 flex gap-2">
        <Input aria-label={t("Title")} placeholder={t("Title, or a TMDB or IMDb link or ID")} value={title} onChange={(e) => setTitle(e.target.value)} />
        <Input aria-label={t("Year")} placeholder={t("Year")} inputMode="numeric" className="w-24" value={year} onChange={(e) => setYear(e.target.value.replace(/\D/g, "").slice(0, 4))} />
        <Button type="submit" variant="secondary">
          <Search className="size-4" /> {t("Search")}
        </Button>
      </form>
      <p className="-mt-2 mb-4 text-xs text-faint">{t("Title, or a TMDB or IMDb link or ID (themoviedb.org/movie/603, tt0133093).")}</p>
      {(cands.isError || apply.isError) && <Alert tone="error">{(cands.error ?? apply.error)?.message}</Alert>}
      {cands.isFetching && <Spinner label={t("Searching TMDB")} />}
      {cands.data?.length === 0 && <p className="py-6 text-center text-sm text-muted">{t("No matches. Try a different title or remove the year.")}</p>}
      <ul className="space-y-2">
        {cands.data?.map((c) => (
          <li key={c.id}>
            <button
              disabled={apply.isPending}
              onClick={() => apply.mutate(c.id)}
              className="flex w-full gap-4 rounded-lg border border-border p-3 text-left hover:border-accent hover:bg-surface-2 disabled:opacity-60"
            >
              <span className="h-24 w-16 shrink-0 overflow-hidden rounded bg-surface-3">{c.posterUrl && <img src={c.posterUrl} alt="" loading="lazy" className="size-full object-cover" />}</span>
              <span className="min-w-0">
                <span className="flex items-center gap-2 font-medium">
                  {c.title} {c.year && <span className="text-muted">({c.year})</span>}
                  {c.current && (
                    <span className="flex items-center gap-1 rounded bg-success/15 px-1.5 text-[11px] text-success">
                      <Check className="size-3" /> {t("Current")}
                    </span>
                  )}
                </span>
                {c.originalTitle && <span className="block text-xs text-faint">{c.originalTitle}</span>}
                {c.overview && <span className="mt-1 line-clamp-2 block text-sm text-muted">{c.overview}</span>}
              </span>
            </button>
          </li>
        ))}
      </ul>
      {apply.isPending && <Spinner label={t("Downloading metadata")} />}
    </Dialog>
  );
}

/**
 * Deletes a title from its page (ADM-11): its files, and those of everything in it, go to the media
 * trash, and the title leaves the library. Only while Allow deleting media files is on.
 */
function DeleteItemDialog({ item, onClose }: { item: ItemDetail; onClose: () => void }) {
  const qc = useQueryClient();
  const navigate = useNavigate();
  const settings = useQuery(settingsQuery);
  const allowed = !!settings.data?.library?.allowMediaDeletion;
  const del = useMutation({
    mutationFn: () => unwrap(api.DELETE("/items/{itemId}", { params: { path: { itemId: item.id } } })),
    onSuccess: (r) => {
      toast(tn("Moved “{title}” to the trash ({count} file).", "Moved “{title}” to the trash ({count} files).", r.deleted, { title: item.title }));
      qc.removeQueries({ queryKey: ["items", item.id] });
      qc.invalidateQueries();
      navigate({ to: "/library/$libraryId", params: { libraryId: String(item.libraryId) } });
    },
  });
  // What deleting a title takes with it besides its own files.
  const code = (s: string) => <code className="text-text">{s}</code>;
  const moves =
    item.type === "show" || item.type === "season"
      ? tr("Its files, and those of every episode in it, move to the <code>.marquee-trash</code> folder in the library folder and are deleted for good when the media trash is emptied (every night, in the maintenance window). Until then you can move them back by hand.", { code })
      : item.type === "artist"
        ? tr("Its files, and those of every album and track in it, move to the <code>.marquee-trash</code> folder in the library folder and are deleted for good when the media trash is emptied (every night, in the maintenance window). Until then you can move them back by hand.", { code })
        : item.type === "album"
          ? tr("Its files, and those of every track in it, move to the <code>.marquee-trash</code> folder in the library folder and are deleted for good when the media trash is emptied (every night, in the maintenance window). Until then you can move them back by hand.", { code })
          : tr("Its files move to the <code>.marquee-trash</code> folder in the library folder and are deleted for good when the media trash is emptied (every night, in the maintenance window). Until then you can move them back by hand.", { code });
  return (
    <Dialog
      open
      onClose={onClose}
      title={t("Delete “{title}”?", { title: item.title })}
      footer={
        <>
          <Button variant="ghost" onClick={onClose}>
            {t("Cancel")}
          </Button>
          <Button variant="danger" disabled={!allowed} loading={del.isPending} onClick={() => del.mutate()}>
            {t("Move to trash")}
          </Button>
        </>
      }
    >
      <div className="space-y-3 text-sm text-muted">
        {settings.isSuccess && !allowed ? (
          <Alert>{t("Turn on 'Allow deleting media files' in Settings → Libraries to delete from here.")}</Alert>
        ) : (
          <>
            <p>{moves}</p>
            <p>{t("It leaves the library now, with its watch history, which doesn't come back if you move the files back.")}</p>
          </>
        )}
        {del.isError && <Alert tone="error">{del.error.message}</Alert>}
      </div>
    </Dialog>
  );
}

/** Admin actions for an item: edit, fix match, refresh, delete. */
export function ItemActions({ item }: { item: ItemDetail }) {
  const updated = useItemUpdated();
  const [open, setOpen] = useState(false);
  const [dialog, setDialog] = useState<"edit" | "match" | "musicMatch" | "move" | "delete" | null>(null);
  const ref = useRef<HTMLDivElement>(null);
  const matchable = item.type === "movie" || item.type === "show";
  const musicMatchable = item.type === "artist" || item.type === "album";
  const navigate = useNavigate();
  const removeCollection = useMutation({
    mutationFn: () => unwrap(api.DELETE("/collections/{collectionId}", { params: { path: { collectionId: item.id } } })),
    onSuccess: () => navigate({ to: "/library/$libraryId", params: { libraryId: String(item.libraryId) }, search: { show: "collections" } }),
  });
  const refresh = useMutation({
    mutationFn: () => unwrap(api.POST("/items/{itemId}/refresh", { params: { path: { itemId: item.id } } })),
    onSuccess: updated,
  });
  // Live TV recordings: commercials found, removed or restorable (404 for anything else).
  const ads = useCommercials(item.id, item.type === "movie" || item.type === "episode");
  const removeAds = useRemoveCommercials(item.id);
  const restoreAds = useRestoreCommercials(item.id);
  const adError = removeAds.error ?? restoreAds.error;
  useEffect(() => {
    if (!open) return;
    const onDown = (e: MouseEvent) => !ref.current?.contains(e.target as Node) && setOpen(false);
    document.addEventListener("mousedown", onDown);
    return () => document.removeEventListener("mousedown", onDown);
  }, [open]);
  const itemCls = "flex w-full items-center gap-3 px-4 py-2 text-left text-sm hover:bg-surface-2 disabled:opacity-50";
  return (
    <>
      <div className="relative" ref={ref}>
        <Button variant="secondary" size="sm" onClick={() => setOpen((v) => !v)} aria-label={t("Edit, fix match, refresh or delete")} title={t("Edit, fix match, refresh or delete")} aria-expanded={open} loading={refresh.isPending}>
          <Pencil className="size-4" />
        </Button>
        {open && (
          <div className="absolute left-0 z-30 mt-2 w-64 overflow-hidden rounded-lg border border-border bg-surface py-1 shadow-2xl" onClick={() => setOpen(false)}>
            <button className={itemCls} onClick={() => setDialog("edit")}>
              <Pencil className="size-4" /> {t("Edit")}
            </button>
            {matchable && (
              <button className={itemCls} onClick={() => setDialog("match")}>
                <Search className="size-4" /> {t("Fix match…")}
              </button>
            )}
            {musicMatchable && (
              <button className={itemCls} onClick={() => setDialog("musicMatch")}>
                <Search className="size-4" /> {t("Fix match…")}
              </button>
            )}
            {item.type === "track" && (
              <button className={itemCls} onClick={() => setDialog("move")}>
                <Disc3 className="size-4" /> {t("Move to album…")}
              </button>
            )}
            {matchable && item.matchState === "matched" && (
              <button className={itemCls} onClick={() => refresh.mutate()}>
                <RefreshCw className="size-4" /> {t("Refresh metadata")}
              </button>
            )}
            {ads.data && (
              <>
                <div className="mt-1 border-t border-border px-4 pt-2 pb-1 text-xs text-muted">{commercialsText(ads.data)}</div>
                {canRemove(ads.data) && (
                  <button className={itemCls} onClick={() => window.confirm(t(removeConfirm)) && removeAds.mutate()}>
                    <Scissors className="size-4" /> {t("Remove commercials now")}
                  </button>
                )}
                {ads.data.canRestore && (
                  <button className={itemCls} onClick={() => window.confirm(t(restoreConfirm)) && restoreAds.mutate()}>
                    <History className="size-4" /> {t("Restore original")}
                  </button>
                )}
              </>
            )}
            {item.type === "collection" ? (
              <button
                className={itemCls + " text-danger"}
                onClick={() => window.confirm(t("Delete the collection “{title}”? Its titles stay in the library.", { title: item.title })) && removeCollection.mutate()}
              >
                <Trash2 className="size-4" /> {t("Delete collection")}
              </button>
            ) : (
              <button className={itemCls + " mt-1 border-t border-border pt-2 text-danger"} onClick={() => setDialog("delete")}>
                <Trash2 className="size-4" /> {t("Delete…")}
              </button>
            )}
          </div>
        )}
      </div>
      {refresh.isError && <span className="text-sm text-danger">{refresh.error.message}</span>}
      {adError && <span className="text-sm text-danger">{adError.message}</span>}
      {dialog === "match" && <FixMatchDialog item={item} onClose={() => setDialog(null)} />}
      {dialog === "musicMatch" && <MusicMatchDialog item={item} onClose={() => setDialog(null)} />}
      {dialog === "move" && <MoveTrackDialog track={item} onClose={() => setDialog(null)} />}
      {dialog === "edit" && <EditMetadataDialog item={item} onClose={() => setDialog(null)} />}
      {dialog === "delete" && <DeleteItemDialog item={item} onClose={() => setDialog(null)} />}
    </>
  );
}
