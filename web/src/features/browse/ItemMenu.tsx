import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "@/components/Toast";
import { useNavigate } from "@tanstack/react-router";
import { Bookmark, BookmarkMinus, CircleCheck, CircleSlash, Compass, Disc3, EyeOff, Heart, HeartOff, Layers, ListEnd, ListPlus, ListStart, MoreHorizontal, Radio, Shuffle, ThumbsDown, Tv, UserRound } from "lucide-react";
import { clsx } from "clsx";
import { useState, type MouseEvent } from "react";
import { api, unwrap } from "@/api/client";
import { allowsPersonalCollections, fetchLeaves, librariesQuery, meQuery } from "@/api/queries";
import type { ItemSummary } from "@/api/types";
import { Menu, MenuDivider, MenuItem } from "@/components/Menu";
import { t } from "@/i18n";
import { JourneyDialog } from "../music/Journey";
import { useSetDisliked } from "../music/Rating";
import { useRadio } from "../music/useRadio";
import { AddToPlaylistDialog } from "../playlists/AddToPlaylist";
import { AddToMyCollectionDialog } from "../playlists/MyCollections";
import { useMusicActions } from "../player/MusicPlayer";
import { AddToCollectionDialog } from "./AddToCollection";
import { MoveTrackDialog } from "./MusicFixes";
import { favoriteTypes, useSetFavorite } from "./Favorite";
import { hasWatchState, isWatched, markableTypes, useMarkWatched, useRemoveFromContinueWatching } from "./watched";

const music = new Set(["track", "album", "artist"]);
const watchable = new Set(["movie", "show", "episode", "video"]);
// What a person's own collection can hold (USER-23).
const collectable = new Set(["movie", "show", "season", "episode", "video"]);

/** The "…" menu on tracks, albums, artists and videos: queue, playlist, collection and watch-state actions. */
export function ItemMenu({
  item,
  className,
  continueWatching,
  suggestion,
  open,
  onOpenChange,
  floating,
}: {
  item: ItemSummary;
  className?: string;
  /** The item is a Continue Watching tile: offer to remove it from the row (USER-6). */
  continueWatching?: boolean;
  /** The item is on a Home suggestion row: offer Not interested (USER-16). */
  suggestion?: boolean;
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
  floating?: boolean;
}) {
  const markWatched = useMarkWatched();
  const removeCw = useRemoveFromContinueWatching();
  const watched = isWatched(item);
  const player = useMusicActions();
  const navigate = useNavigate();
  const [adding, setAdding] = useState(false);
  const [journey, setJourney] = useState(false);
  const [collecting, setCollecting] = useState(false);
  const [moving, setMoving] = useState(false);
  const radio = useRadio();
  const qc = useQueryClient();
  const admin = !!useQuery(meQuery).data?.isAdmin;
  // Offered only where the item's library lets people keep their own collections. Selected
  // down to that answer: every tile has this menu, and the libraries are polled during a scan.
  const collects = useQuery({ ...librariesQuery, select: (libs) => allowsPersonalCollections(libs.find((l) => l.id === item.libraryId)) });
  const canCollect = collectable.has(item.type) && !!collects.data;
  const watchlist = useMutation({
    mutationFn: (on: boolean) =>
      on
        ? unwrap(api.PUT("/items/{itemId}/watchlist", { params: { path: { itemId: item.id } } }))
        : unwrap(api.DELETE("/items/{itemId}/watchlist", { params: { path: { itemId: item.id } } })),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["items"] }),
  });
  const notInterested = useNotInterested();
  const setFavorite = useSetFavorite();
  const setDisliked = useSetDisliked();
  const isMusic = music.has(item.type);
  const leaves = async () => (item.type === "track" ? [item] : await fetchLeaves(item.id));
  // Runs a menu action that loads tracks first; a failed load shows instead of vanishing.
  const withTracks = (fn: () => Promise<void>) => () =>
    void fn().catch((e: Error) => toast(t("Couldn't load the tracks. {error}", { error: e.message }), { tone: "error" }));
  return (
    <>
      <Menu label={t("More actions for {title}", { title: item.title })} trigger={<MoreHorizontal className="size-4" />} className={className} open={open} onOpenChange={onOpenChange} floating={floating}>
        {/* Part-way through (Continue Watching), both: finish it, or start over as unwatched. */}
        {markableTypes.has(item.type) && !watched && (
          <MenuItem icon={<CircleCheck />} onClick={() => markWatched.mutate({ item, watched: true })}>
            {t("Mark as watched")}
          </MenuItem>
        )}
        {markableTypes.has(item.type) && hasWatchState(item) && (
          <MenuItem icon={<CircleSlash />} onClick={() => markWatched.mutate({ item, watched: false })}>
            {t("Mark as unwatched")}
          </MenuItem>
        )}
        {continueWatching && (
          <MenuItem icon={<EyeOff />} onClick={() => removeCw.mutate(item.id)}>
            {t("Remove from Continue Watching")}
          </MenuItem>
        )}
        {suggestion && (item.type === "movie" || item.type === "show") && (
          <MenuItem icon={<ThumbsDown />} onClick={() => notInterested(item)}>
            {t("Not interested")}
          </MenuItem>
        )}
        {item.type === "episode" && item.grandparentId && (
          <MenuItem icon={<Tv />} onClick={() => navigate({ to: "/item/$itemId", params: { itemId: String(item.grandparentId) } })}>
            {t("Go to show")}
          </MenuItem>
        )}
        {isMusic && (
          <>
            <MenuItem icon={<ListStart />} onClick={withTracks(async () => player.playNext(await leaves()))}>
              {t("Play next")}
            </MenuItem>
            <MenuItem icon={<ListEnd />} onClick={withTracks(async () => player.addToQueue(await leaves()))}>
              {t("Add to queue")}
            </MenuItem>
            <MenuItem icon={<Radio />} onClick={() => radio.mutate({ seed: "item", itemId: item.id })}>
              {t("Start Radio")}
            </MenuItem>
            {item.type === "track" && (
              <MenuItem icon={<Compass />} onClick={() => setJourney(true)}>
                {t("Sound Journey…")}
              </MenuItem>
            )}
            {item.type !== "track" && (
              <MenuItem icon={<Shuffle />} onClick={withTracks(async () => player.play(await fetchLeaves(item.id, { shuffle: true }), 0, { source: item.title }))}>
                {t("Shuffle play")}
              </MenuItem>
            )}
          </>
        )}
        {favoriteTypes.has(item.type) && (
          <MenuItem icon={item.favorite ? <HeartOff /> : <Heart />} onClick={() => setFavorite.mutate({ itemId: item.id, on: !item.favorite })}>
            {item.favorite ? t("Remove from favourites") : t("Add to favourites")}
          </MenuItem>
        )}
        {item.type === "track" && (
          <MenuItem icon={<ThumbsDown className={clsx(item.disliked && "fill-current")} />} onClick={() => setDisliked.mutate({ itemId: item.id, on: !item.disliked })}>
            {item.disliked ? t("Take back thumbs down") : t("Thumbs down")}
          </MenuItem>
        )}
        {watchable.has(item.type) && (
          <MenuItem icon={item.watchlisted ? <BookmarkMinus /> : <Bookmark />} onClick={() => watchlist.mutate(!item.watchlisted)}>
            {item.watchlisted ? t("Remove from watchlist") : t("Add to watchlist")}
          </MenuItem>
        )}
        {isMusic && (
          <MenuItem icon={<ListPlus />} onClick={() => setAdding(true)}>
            {t("Add to playlist…")}
          </MenuItem>
        )}
        {canCollect && (
          <MenuItem icon={<ListPlus />} onClick={() => setAdding(true)}>
            {t("Add to my collection…")}
          </MenuItem>
        )}
        {admin && (item.type === "movie" || item.type === "show" || item.type === "video") && (
          <MenuItem icon={<Layers />} onClick={() => setCollecting(true)}>
            {t("Add to library collection…")}
          </MenuItem>
        )}
        {admin && item.type === "track" && (
          <MenuItem icon={<Disc3 />} onClick={() => setMoving(true)}>
            {t("Move to album…")}
          </MenuItem>
        )}
        {item.type === "track" && (item.parentId || item.grandparentId) && <MenuDivider />}
        {item.type === "track" && item.parentId && (
          <MenuItem icon={<Disc3 />} onClick={() => navigate({ to: "/item/$itemId", params: { itemId: String(item.parentId) } })}>
            {t("Go to album")}
          </MenuItem>
        )}
        {item.type === "track" && item.grandparentId && (
          <MenuItem icon={<UserRound />} onClick={() => navigate({ to: "/item/$itemId", params: { itemId: String(item.grandparentId) } })}>
            {t("Go to artist")}
          </MenuItem>
        )}
      </Menu>
      {adding && isMusic && <AddToPlaylistDialog item={item} onClose={() => setAdding(false)} />}
      {adding && !isMusic && <AddToMyCollectionDialog item={item} onClose={() => setAdding(false)} />}
      {collecting && <AddToCollectionDialog item={item} onClose={() => setCollecting(false)} />}
      {moving && <MoveTrackDialog track={item} onClose={() => setMoving(false)} />}
      {journey && <JourneyDialog from={item} onClose={() => setJourney(false)} />}
    </>
  );
}

/**
 * A poster tile's "…" menu: shows on hover in the tile's corner, and right-click on the tile opens it.
 * Put it inside a `relative group/tile` element and pass that element `onContextMenu`.
 */
export function useTileMenu(item: ItemSummary, opts?: { continueWatching?: boolean; suggestion?: boolean }) {
  const [open, setOpen] = useState(false);
  return {
    onContextMenu: (e: MouseEvent) => {
      e.preventDefault();
      setOpen(true);
    },
    menu: (
      <div
        className={clsx(
          "absolute top-1.5 right-1.5 z-20 rounded-full bg-black/70 text-white transition-opacity [&>div>button]:text-white",
          open ? "opacity-100" : "opacity-0 group-hover/tile:opacity-100 focus-within:opacity-100",
        )}
      >
        <ItemMenu item={item} continueWatching={opts?.continueWatching} suggestion={opts?.suggestion} open={open} onOpenChange={setOpen} floating />
      </div>
    ),
  };
}

/**
 * Not interested (USER-16): the title leaves Home's suggestion rows at once (and stops being
 * suggested anywhere), with Undo in the toast. Returns the action.
 */
export function useNotInterested() {
  const qc = useQueryClient();
  const set = (item: ItemSummary, on: boolean) =>
    unwrap(
      on
        ? api.PUT("/items/{itemId}/not-interested", { params: { path: { itemId: item.id } } })
        : api.DELETE("/items/{itemId}/not-interested", { params: { path: { itemId: item.id } } }),
    ).then(() => qc.invalidateQueries({ queryKey: ["items"] }));
  return (item: ItemSummary) =>
    void set(item, true)
      .then(() =>
        toast(t("We won't suggest {title} again.", { title: item.title }), {
          action: { label: t("Undo"), onClick: () => void set(item, false).catch(() => {}) },
        }),
      )
      .catch((e: Error) => toast(e.message, { tone: "error" }));
}
