import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Link, useNavigate, useParams } from "@tanstack/react-router";
import { clsx } from "clsx";
import { ChevronLeft, Combine, FolderInput, ImagePlus, GripVertical, ListChecks, Pencil, Play, Share2, Shuffle, Trash2, X } from "lucide-react";
import { useState } from "react";
import { api, imageUrl, unwrap } from "@/api/client";
import { playlistItemsQuery, playlistQuery } from "@/api/queries";
import type { Playlist, PlaylistEntry } from "@/api/types";
import { Alert, Button, Dialog, Input, Spinner } from "@/components/ui";
import { t, tn } from "@/i18n";
import { formatDuration, formatTrackTime } from "../browse/format";
import { CollectionPage } from "./CollectionPage";
import { PictureDialog } from "./Picture";
import { ItemMenu } from "../browse/ItemMenu";
import { TrackRadioButton } from "../music/RadioButtons";
import { RowRating } from "../music/Rating";
import { RowFavorite } from "../browse/Favorite";
import { useMusicState } from "../player/MusicPlayer";
import { PlaylistMosaic } from "./PlaylistMosaic";
import { PinToHomeButton } from "../home/EditHome";
import { RulesEditor, rulesValid } from "./RulesEditor";
import { MoveToFolderDialog } from "./Folders";
import { CombinePlaylistsDialog } from "./Combine";
import { RemoveSharedDialog, ShareDialog, SharedIcon, sharedByText, sharedText } from "./Sharing";
import type { SmartRules } from "@/api/types";
import { Sparkles } from "lucide-react";

export function PlaylistPage() {
  const { playlistId } = useParams({ from: "/playlist/$playlistId" });
  const id = Number(playlistId);
  const pl = useQuery(playlistQuery(id));
  if (pl.isPending) return <Spinner />;
  if (pl.isError) return <div className="p-8"><Alert tone="error">{pl.error.message}</Alert></div>;
  // A playlist of kind video is a collection (USER-23): a grid of titles, with nothing to play.
  return pl.data.kind === "video" ? <CollectionPage key={id} collection={pl.data} /> : <MusicPlaylistPage key={id} playlist={pl.data} />;
}

function MusicPlaylistPage({ playlist: p }: { playlist: Playlist }) {
  const id = p.id;
  const qc = useQueryClient();
  const navigate = useNavigate();
  const music = useMusicState();
  const entries = useQuery(playlistItemsQuery(id));
  const [renaming, setRenaming] = useState<string | null>(null);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const [sharing, setSharing] = useState(false);
  const [removing, setRemoving] = useState(false);
  const [filing, setFiling] = useState(false);
  const [combining, setCombining] = useState(false);
  const [picturing, setPicturing] = useState(false);
  const [drag, setDrag] = useState<number | null>(null);
  const [editingRules, setEditingRules] = useState<SmartRules | null>(null);
  const saveRules = useMutation({
    mutationFn: (rules: SmartRules) => unwrap(api.PATCH("/playlists/{playlistId}", { params: { path: { playlistId: id } }, body: { rules } })),
    onSuccess: () => {
      setEditingRules(null);
      invalidate();
    },
  });
  const [over, setOver] = useState<number | null>(null);
  const invalidate = () => qc.invalidateQueries({ queryKey: ["playlists"] });

  const rename = useMutation({
    mutationFn: (title: string) => unwrap(api.PATCH("/playlists/{playlistId}", { params: { path: { playlistId: id } }, body: { title } })),
    onSuccess: () => {
      setRenaming(null);
      invalidate();
    },
  });
  const del = useMutation({
    mutationFn: () => unwrap(api.DELETE("/playlists/{playlistId}", { params: { path: { playlistId: id } } })),
    onSuccess: () => {
      invalidate();
      navigate({ to: "/playlists" });
    },
  });
  const remove = useMutation({
    mutationFn: (entryId: number) => unwrap(api.DELETE("/playlists/{playlistId}/items/{entryId}", { params: { path: { playlistId: id, entryId } } })),
    onSuccess: invalidate,
  });
  const move = useMutation({
    mutationFn: ({ entryId, after }: { entryId: number; after?: number }) =>
      unwrap(api.PATCH("/playlists/{playlistId}/items/{entryId}", { params: { path: { playlistId: id, entryId } }, body: after ? { afterEntryId: after } : {} })),
    onMutate: ({ entryId, after }) => {
      // Reorder optimistically so the drop feels instant.
      qc.setQueryData(playlistItemsQuery(id).queryKey, (old) => {
        if (!old) return old;
        const items = old.items.filter((e) => e.entryId !== entryId);
        const moved = old.items.find((e) => e.entryId === entryId)!;
        const at = after ? items.findIndex((e) => e.entryId === after) + 1 : 0;
        items.splice(at, 0, moved);
        return { ...old, items };
      });
    },
    onSettled: invalidate,
  });

  const list: PlaylistEntry[] = entries.data?.items ?? [];
  const items = list.map((e) => e.item);
  // Someone else's playlist (shared with you) can be played but not changed; a smart one's tracks
  // come from its rules.
  const fixedTracks = !!p.rules || !!p.readOnly;

  // A smart playlist is generated: a thumbs down takes a song out of it (MUSIC-25).
  const play = (start: number, shuffle = false) => music.play(items, start, { shuffle, source: p.title, station: !!p.rules });
  // Dropping on a row moves the dragged entry into that row's position.
  const drop = (target: number) => {
    if (drag === null) return;
    const from = list.findIndex((e) => e.entryId === drag);
    if (from < 0 || from === target) return;
    const without = list.filter((e) => e.entryId !== drag);
    move.mutate({ entryId: drag, after: target > 0 ? without[target - 1]?.entryId : undefined });
  };

  return (
    <div className="p-6 lg:p-8">
      <Link to="/playlists" className="mb-3 inline-flex items-center gap-1 text-sm text-muted hover:text-text">
        <ChevronLeft className="size-4" aria-hidden /> {t("Playlists")}
      </Link>
      <header className="mb-8 flex flex-col gap-6 sm:flex-row sm:items-end">
        <PlaylistMosaic playlist={p} size={400} className="size-48 shadow-xl" />
        <div className="min-w-0 flex-1">
          <div className="flex items-center gap-1.5 text-xs font-semibold tracking-wider text-faint uppercase">
            {p.rules && <Sparkles className="size-3.5 text-accent" aria-hidden />}
            {p.rules ? t("Smart playlist") : t("Playlist")}
          </div>
          {renaming === null ? (
            <h1 className="mt-1 flex items-center gap-2 text-3xl font-bold">
              <span className="truncate">{p.title}</span>
              {!p.readOnly && (
                <button onClick={() => setRenaming(p.title)} className="rounded p-1 text-muted hover:bg-surface-2 hover:text-text" aria-label={t("Rename playlist")}>
                  <Pencil className="size-4" />
                </button>
              )}
            </h1>
          ) : (
            <form
              className="mt-1 flex max-w-md gap-2"
              onSubmit={(e) => {
                e.preventDefault();
                if (renaming.trim()) rename.mutate(renaming.trim());
              }}
            >
              <Input aria-label={t("Playlist name")} autoFocus value={renaming} maxLength={200} onChange={(e) => setRenaming(e.target.value)} />
              <Button type="submit" variant="primary" loading={rename.isPending}>
                {t("Save")}
              </Button>
              <Button type="button" variant="ghost" onClick={() => setRenaming(null)}>
                {t("Cancel")}
              </Button>
            </form>
          )}
          <div className="mt-2 text-sm text-muted">
            {tn("{count} track", "{count} tracks", p.itemCount)} · {formatDuration(p.durationMs)}
          </div>
          {(p.readOnly || sharedText(p)) && (
            <div className="mt-1 flex items-center gap-1.5 text-sm text-muted" data-testid="playlist-sharing-note">
              <SharedIcon playlist={p} />
              {p.readOnly ? sharedByText(p) : sharedText(p)}
            </div>
          )}
          <div className="mt-5 flex flex-wrap gap-3">
            <Button variant="primary" disabled={!items.length} onClick={() => play(0)}>
              <Play className="size-4 fill-current" /> {t("Play")}
            </Button>
            <Button disabled={!items.length} onClick={() => play(0, true)}>
              <Shuffle className="size-4" /> {t("Shuffle")}
            </Button>
            {p.rules && !p.readOnly && (
              <Button variant="ghost" onClick={() => setEditingRules(p.rules!)}>
                <Sparkles className="size-4" /> {t("Edit rules")}
              </Button>
            )}
            {!fixedTracks && (
              <Link
                to="/playlist/$playlistId/edit"
                params={{ playlistId: String(id) }}
                className="inline-flex h-10 items-center gap-2 rounded-md px-4 text-sm font-medium text-muted hover:bg-surface-2 hover:text-text"
                data-testid="edit-playlist"
              >
                <ListChecks className="size-4" /> {t("Edit tracks")}
              </Link>
            )}
            <Button variant="ghost" onClick={() => setCombining(true)}>
              <Combine className="size-4" /> {t("Combine")}
            </Button>
            <PinToHomeButton kind="playlist" id={id} />
            {!p.readOnly && (
              <Button variant="ghost" onClick={() => setSharing(true)}>
                <Share2 className="size-4" /> {t("Share")}
              </Button>
            )}
            {!p.readOnly && (
              <Button variant="ghost" onClick={() => setPicturing(true)}>
                <ImagePlus className="size-4" /> {t("Change picture")}
              </Button>
            )}
            <Button variant="ghost" onClick={() => setFiling(true)}>
              <FolderInput className="size-4" /> {t("Folder")}
            </Button>
            {p.readOnly ? (
              <Button variant="ghost" onClick={() => setRemoving(true)}>
                <Trash2 className="size-4" /> {t("Remove")}
              </Button>
            ) : (
              <Button variant="ghost" onClick={() => setConfirmDelete(true)}>
                <Trash2 className="size-4" /> {t("Delete")}
              </Button>
            )}
          </div>
        </div>
      </header>
      {(rename.isError || remove.isError || move.isError) && <Alert tone="error">{(rename.error ?? remove.error ?? move.error)?.message}</Alert>}
      {entries.isPending && <Spinner />}
      {list.length === 0 && entries.isSuccess && (
        <p className="text-muted">
          {p.readOnly
            ? t("This playlist is empty.")
            : p.rules
              ? t("No tracks match these rules yet. Try loosening them with “Edit rules”.")
              : t("This playlist is empty. Use “Add to playlist” on songs, albums or artists.")}
        </p>
      )}
      <ol className="empty:hidden divide-y divide-border rounded-lg border border-border bg-surface">
        {list.map((e, i) => {
          const it = e.item;
          const art = it.images?.poster;
          return (
            <li
              key={e.entryId}
              draggable={!fixedTracks}
              onDragStart={() => setDrag(e.entryId)}
              onDragOver={(ev) => {
                ev.preventDefault();
                setOver(i);
              }}
              onDragEnd={() => {
                setDrag(null);
                setOver(null);
              }}
              onDrop={(ev) => {
                ev.preventDefault();
                drop(i);
                setDrag(null);
                setOver(null);
              }}
              className={clsx(
                "group flex items-center gap-3 px-3 py-2 hover:bg-surface-2",
                music.current?.item.id === it.id && "text-accent",
                drag === e.entryId && "opacity-40",
                over === i && drag !== null && drag !== e.entryId && "border-t-2 border-t-accent",
              )}
            >
              {!fixedTracks && <GripVertical className="size-4 shrink-0 cursor-grab text-faint max-sm:hidden" aria-hidden />}
              <span className="w-6 shrink-0 text-right text-sm text-faint tabular-nums max-sm:hidden">{i + 1}</span>
              <button onClick={() => play(i)} className="flex min-w-0 flex-1 items-center gap-3 text-left" disabled={!it.available}>
                <span className="size-10 shrink-0 overflow-hidden rounded bg-surface-3">
                  {art && <img src={imageUrl(art, 40)} alt="" loading="lazy" className="size-full object-cover" />}
                </span>
                <span className="min-w-0">
                  <span className={clsx("block truncate text-sm", !it.available && "text-faint line-through")}>{it.title}</span>
                  <span className="block truncate text-xs text-muted">{[it.artistCredit ?? it.grandparentTitle, it.parentTitle].filter(Boolean).join(" · ")}</span>
                </span>
              </button>
              <Link to="/item/$itemId" params={{ itemId: String(it.parentId ?? it.id) }} className="hidden text-xs text-muted hover:underline md:block">
                {t("Album")}
              </Link>
              <RowFavorite item={it} />
              <RowRating item={it} className="max-sm:hidden" />
              <TrackRadioButton item={it} />
              <span className="w-14 shrink-0 text-right text-sm text-muted tabular-nums max-sm:hidden">{formatTrackTime(it.durationMs)}</span>
              <ItemMenu item={it} />
              <button hidden={fixedTracks} onClick={() => remove.mutate(e.entryId)} className="rounded p-1 text-muted opacity-0 group-hover:opacity-100 hover:text-text focus:opacity-100" aria-label={t("Remove {title}", { title: it.title })}>
                <X className="size-4" />
              </button>
            </li>
          );
        })}
      </ol>
      <Dialog
        open={!!editingRules}
        wide
        onClose={() => setEditingRules(null)}
        title={t("Smart playlist rules")}
        footer={
          <>
            <Button variant="ghost" onClick={() => setEditingRules(null)}>
              {t("Cancel")}
            </Button>
            <Button variant="primary" disabled={!editingRules || !rulesValid(editingRules)} loading={saveRules.isPending} onClick={() => editingRules && saveRules.mutate(editingRules)}>
              {t("Save")}
            </Button>
          </>
        }
      >
        {saveRules.isError && <Alert tone="error">{saveRules.error.message}</Alert>}
        {editingRules && <RulesEditor value={editingRules} onChange={setEditingRules} />}
      </Dialog>
      <Dialog
        open={confirmDelete}
        onClose={() => setConfirmDelete(false)}
        title={t("Delete playlist?")}
        footer={
          <>
            <Button variant="ghost" onClick={() => setConfirmDelete(false)}>
              {t("Cancel")}
            </Button>
            <Button variant="danger" loading={del.isPending} onClick={() => del.mutate()}>
              {t("Delete")}
            </Button>
          </>
        }
      >
        <p className="text-sm text-muted">{t("“{title}” will be deleted. The media in it isn’t affected.", { title: p.title })}</p>
      </Dialog>
      {picturing && <PictureDialog playlist={p} onClose={() => setPicturing(false)} />}
      {filing && <MoveToFolderDialog playlist={p} onClose={() => setFiling(false)} />}
      {combining && <CombinePlaylistsDialog scope={{ kind: "audio" }} initial={[id]} onClose={() => setCombining(false)} />}
      {sharing && <ShareDialog playlist={p} onClose={() => setSharing(false)} />}
      {removing && <RemoveSharedDialog playlist={p} onClose={() => setRemoving(false)} onRemoved={() => navigate({ to: "/playlists" })} />}
    </div>
  );
}
