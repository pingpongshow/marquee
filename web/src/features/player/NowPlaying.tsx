import { Link } from "@tanstack/react-router";
import { clsx } from "clsx";
import { useQuery } from "@tanstack/react-query";
import {
  ChevronDown,
  GripVertical,
  ListMusic,
  ListPlus,
  Maximize2,
  MicVocal,
  Moon,
  MoreHorizontal,
  Pause,
  Play,
  Plus,
  Repeat,
  Repeat1,
  Shuffle,
  SkipBack,
  SlidersVertical,
  SkipForward,
  Star,
  ThumbsDown,
  ThumbsUp,
  Volume2,
  X,
} from "lucide-react";
import { memo, useEffect, useRef, useState, type ReactNode } from "react";
import { api, imageUrl, unwrap } from "@/api/client";
import { Menu, MenuItem } from "@/components/Menu";
import { Rating } from "../music/Rating";
import { FavoriteButton, RowFavorite } from "../browse/Favorite";
import { itemQuery } from "@/api/queries";
import { t, tk, tn } from "@/i18n";
import type { ItemSummary } from "@/api/types";
import { ignoreShortcut } from "@/lib/keys";
import {
  useMusic,
  useMusicActions,
  useMusicState,
  type DJMode,
} from "./MusicPlayer";
import type { Entry } from "./queue";
import { EqualizerSheet } from "./Equalizer";
import { audioQualityLabel, isHiRes, setShowAudioQuality, streamedLabel, useShowAudioQuality } from "./audioQuality";
import { AddToPlaylistDialog } from "../playlists/AddToPlaylist";
import { queueTitle, SaveAsPlaylistDialog } from "../playlists/SaveAsPlaylist";

export function fmtTime(s: number) {
  if (!isFinite(s) || s < 0) return "0:00";
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const sec = String(Math.floor(s % 60)).padStart(2, "0");
  return h ? `${h}:${String(m).padStart(2, "0")}:${sec}` : `${m}:${sec}`;
}

const artist = (t: ItemSummary) => t.artistCredit ?? t.grandparentTitle ?? "";

/** Average colour of an artwork image, for tinting the Now Playing background. */
function useArtworkColor(artworkId?: number) {
  const [color, setColor] = useState<string | null>(null);
  useEffect(() => {
    if (!artworkId) return;
    let cancelled = false;
    const img = new Image();
    img.onload = () => {
      if (cancelled) return;
      const c = document.createElement("canvas");
      c.width = c.height = 16;
      const ctx = c.getContext("2d");
      if (!ctx) return;
      ctx.drawImage(img, 0, 0, 16, 16);
      const d = ctx.getImageData(0, 0, 16, 16).data;
      let r = 0,
        g = 0,
        b = 0,
        n = 0;
      for (let i = 0; i < d.length; i += 4) {
        // Skip near-black and near-white pixels so borders don't wash the colour out.
        const [pr = 0, pg = 0, pb = 0] = [d[i], d[i + 1], d[i + 2]];
        const sum = pr + pg + pb;
        if (sum < 60 || sum > 720) continue;
        r += pr;
        g += pg;
        b += pb;
        n++;
      }
      if (n)
        setColor(
          `rgb(${Math.round(r / n)} ${Math.round(g / n)} ${Math.round(b / n)})`,
        );
    };
    img.src = imageUrl(artworkId, 32);
    return () => {
      cancelled = true;
    };
  }, [artworkId]);
  return artworkId ? color : null;
}

function Scrubber({ className }: { className?: string }) {
  const m = useMusic();
  const d =
    isFinite(m.duration) && m.duration > 0
      ? m.duration
      : (m.current?.item.durationMs ?? 0) / 1000;
  return (
    <input
      type="range"
      min={0}
      max={d || 1}
      step={0.5}
      value={Math.min(m.time, d || 1)}
      onChange={(e) => m.seek(Number(e.target.value))}
      aria-label={t("Seek")}
      className={clsx("w-full accent-[var(--color-accent)]", className)}
    />
  );
}

function Controls({ large }: { large?: boolean }) {
  const m = useMusicState();
  const btn = large
    ? "rounded-full p-3 hover:bg-white/10"
    : "rounded-full p-2 hover:bg-surface-2";
  const icon = large ? "size-7" : "size-5";
  const RepeatIcon = m.queue.repeat === "one" ? Repeat1 : Repeat;
  return (
    <div className={clsx("flex items-center", large ? "gap-4" : "gap-1")}>
      <button
        onClick={m.toggleShuffle}
        className={clsx(btn, m.queue.shuffled ? "text-accent" : "opacity-70")}
        aria-label={t("Shuffle")}
        aria-pressed={m.queue.shuffled}
      >
        <Shuffle className={large ? "size-5" : "size-4"} />
      </button>
      <button onClick={m.prev} className={btn} aria-label={t("Previous track")}>
        <SkipBack className={clsx(icon, "fill-current")} />
      </button>
      <button
        onClick={m.toggle}
        className={clsx(
          "rounded-full bg-accent text-on-accent",
          large ? "p-4" : "p-2.5",
        )}
        aria-label={m.playing ? t("Pause") : t("Play")}
      >
        {m.playing ? (
          <Pause className={clsx(icon, "fill-current")} />
        ) : (
          <Play className={clsx(icon, "fill-current")} />
        )}
      </button>
      <button onClick={m.next} className={btn} aria-label={t("Next track")}>
        <SkipForward className={clsx(icon, "fill-current")} />
      </button>
      <button
        onClick={m.cycleRepeat}
        className={clsx(
          btn,
          m.queue.repeat !== "off" ? "text-accent" : "opacity-70",
        )}
        aria-label={m.queue.repeat === "one" ? t("Repeat: one") : m.queue.repeat === "all" ? t("Repeat: all") : t("Repeat: off")}
      >
        <RepeatIcon className={large ? "size-5" : "size-4"} />
      </button>
    </div>
  );
}

function Volume({ className }: { className?: string }) {
  const m = useMusicState();
  return (
    <div className={clsx("items-center gap-2", className)}>
      <Volume2 className="size-4 opacity-70" aria-hidden />
      <input
        type="range"
        min={0}
        max={1}
        step={0.02}
        value={m.volume}
        aria-label={t("Volume")}
        className="w-24 accent-[var(--color-accent)]"
        onChange={(e) => m.setVolume(Number(e.target.value))}
      />
    </div>
  );
}

function Art({
  item,
  size,
  className,
}: {
  item: ItemSummary;
  size: number;
  className?: string;
}) {
  return (
    <div
      className={clsx(
        "shrink-0 overflow-hidden rounded bg-surface-3",
        className,
      )}
    >
      {item.images?.poster && (
        <img
          src={imageUrl(item.images.poster, size)}
          alt=""
          className="size-full object-cover"
        />
      )}
    </div>
  );
}

/** The persistent bar at the bottom of the app. */
export function MiniPlayer() {
  const m = useMusic();
  const track = m.current!.item;
  const [queueOpen, setQueueOpen] = useState(false);
  return (
    <div className="theme-bar fixed inset-x-0 bottom-0 z-40 border-t border-border backdrop-blur pointer-coarse:backdrop-blur-none">
      {/* Its own row, as tall as the slider's handle (Safari's is ~20 px), so the handle
          never sits on the artwork below. */}
      <div className="px-3 pt-1 sm:px-4">
        <Scrubber className="block h-5" />
      </div>
      <div className="flex items-center gap-3 px-3 pb-2 sm:gap-4 sm:px-4">
        <button
          onClick={() => m.setExpanded(true)}
          className="flex min-w-0 flex-1 items-center gap-3 text-left"
          aria-label={t("Open Now Playing")}
        >
          <Art item={track} size={48} className="size-12" />
          <div className="min-w-0">
            <div className="truncate text-sm font-medium">{track.title}</div>
            <div className="truncate text-xs text-muted">
              {artist(track)}
              {track.parentTitle ? ` · ${track.parentTitle}` : ""}
            </div>
          </div>
        </button>
        {track.type === "track" && <BarTrackActions item={track} />}
        <span className="hidden text-xs text-muted tabular-nums md:inline">
          {fmtTime(m.time)} /{" "}
          {fmtTime(
            isFinite(m.duration) ? m.duration : (track.durationMs ?? 0) / 1000,
          )}
        </span>
        <div className="hidden sm:block">
          <Controls />
        </div>
        <button
          onClick={m.toggle}
          className="rounded-full bg-accent p-2.5 text-on-accent sm:hidden"
          aria-label={m.playing ? t("Pause") : t("Play")}
        >
          {m.playing ? (
            <Pause className="size-5 fill-current" />
          ) : (
            <Play className="size-5 fill-current" />
          )}
        </button>
        <Volume className="hidden lg:flex" />
        <button
          onClick={() => setQueueOpen((v) => !v)}
          className={clsx(
            "hidden rounded-full p-2 hover:bg-surface-2 sm:block",
            queueOpen && "text-accent",
          )}
          aria-label={t("Queue")}
          aria-expanded={queueOpen}
        >
          <ListMusic className="size-5" />
        </button>
        <button
          onClick={() => m.setExpanded(true)}
          className="hidden rounded-full p-2 hover:bg-surface-2 sm:block"
          aria-label={t("Full screen player")}
        >
          <Maximize2 className="size-4" />
        </button>
        <button
          onClick={m.close}
          className="rounded-full p-2 text-muted hover:bg-surface-2"
          aria-label={t("Close player")}
        >
          <X className="size-4" />
        </button>
      </div>
      {queueOpen && (
        <div className="absolute right-2 bottom-full mb-2 flex max-h-[70vh] w-96 max-w-[calc(100vw-1rem)] flex-col overflow-hidden rounded-lg border border-border bg-surface shadow-2xl">
          <QueueList />
        </div>
      )}
    </div>
  );
}

/** The playing track as it is now, not as it was queued (the queue holds a snapshot). */
function useFreshTrack(item: ItemSummary): ItemSummary {
  const fresh = useQuery(itemQuery(item.id)).data;
  // They're left out when unset, so a cleared rating, heart or thumbs down mustn't fall back to the snapshot.
  return fresh ? { ...item, favorite: fresh.favorite, userRating: fresh.userRating, disliked: fresh.disliked, liked: fresh.liked } : item;
}

/** The queue row of the playing track, whose heart can be changed from the bar or Now Playing. */
function FreshRowFavorite({ item }: { item: ItemSummary }) {
  return <RowFavorite item={useFreshTrack(item)} />;
}

/** Opens above its button, clear of the bar; closes on a click elsewhere or Escape. */
function BarPopover({ label, trigger, className, children }: { label: string; trigger: ReactNode; className?: string; children: ReactNode }) {
  const [open, setOpen] = useState(false);
  const box = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!open) return;
    const onDown = (e: MouseEvent) => !box.current?.contains(e.target as Node) && setOpen(false);
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && setOpen(false);
    document.addEventListener("mousedown", onDown);
    document.addEventListener("keydown", onKey);
    return () => {
      document.removeEventListener("mousedown", onDown);
      document.removeEventListener("keydown", onKey);
    };
  }, [open]);
  return (
    <div ref={box} className={clsx("relative", className)}>
      <button onClick={() => setOpen((v) => !v)} className={clsx("flex items-center gap-1 rounded-full p-2 hover:bg-surface-2", open && "text-accent")} aria-label={label} title={label} aria-expanded={open}>
        {trigger}
      </button>
      {open && <div className="absolute right-0 bottom-full z-10 mb-5 rounded-lg border border-border bg-surface p-2 shadow-2xl">{children}</div>}
    </div>
  );
}

const ratingText = (v?: number) => (v ? tn("Rated {count} star", "Rated {count} stars", v / 2) : t("Not rated"));

/**
 * The bar's add to playlist, heart, and rating with its thumbs down for the playing track. They sit in the bar on a
 * wide screen; on a narrower one they're tucked behind one button so the title keeps its room.
 * Memoised: the bar redraws with the playhead.
 */
const BarTrackActions = memo(function BarTrackActions({ item }: { item: ItemSummary }) {
  const track = useFreshTrack(item);
  // The track the dialog opened for, even if the music moves on while it's open.
  const [adding, setAdding] = useState<ItemSummary | null>(null);
  const rating = <Rating key={track.id} itemId={track.id} value={track.userRating} label={ratingText} testId="bar-rating" song={track} thumbsUp />;
  return (
    <>
      <div className="hidden items-center lg:flex" data-testid="bar-actions">
        <button onClick={() => setAdding(track)} className="rounded-full p-2 hover:bg-surface-2" aria-label={t("Add {title} to a playlist", { title: track.title })} title={t("Add to playlist")}>
          <Plus className="size-5" />
        </button>
        <FavoriteButton key={track.id} item={track} />
        <BarPopover
          label={
            track.disliked
              ? t("You gave this a thumbs down")
              : track.liked
                ? t("You gave this a thumbs up")
                : track.userRating
                  ? tn("Your rating: {count} star", "Your rating: {count} stars", track.userRating / 2)
                  : t("Rate this track")
          }
          trigger={
            track.disliked ? (
              <ThumbsDown className="size-5 fill-accent text-accent" aria-hidden />
            ) : track.liked && !track.userRating ? (
              <ThumbsUp className="size-5 fill-accent text-accent" aria-hidden />
            ) : (
              <>
                <Star className={clsx("size-5", track.userRating && "fill-accent text-accent")} aria-hidden />
                {!!track.userRating && <span className="text-xs tabular-nums">{track.userRating / 2}</span>}
              </>
            )
          }
        >
          {rating}
        </BarPopover>
      </div>
      <BarPopover label={t("Add to playlist, favourite or rate")} trigger={<MoreHorizontal className="size-5" />} className="lg:hidden">
        <div className="w-68 space-y-1" data-testid="bar-actions-tucked">
          <div className="flex items-center justify-between gap-2 px-2 py-1">
            <span className="text-sm">{t("Your rating")}</span>
            {rating}
          </div>
          <div className="flex items-center justify-between gap-2 px-2 py-1">
            <span className="text-sm">{t("Favourite")}</span>
            <FavoriteButton key={track.id} item={track} />
          </div>
          <button onClick={() => setAdding(track)} className="flex w-full items-center justify-between gap-2 rounded-md px-2 py-1.5 text-left text-sm hover:bg-surface-2">
            {t("Add to playlist")}
            <Plus className="size-5" aria-hidden />
          </button>
        </div>
      </BarPopover>
      {adding && <AddToPlaylistDialog item={adding} onClose={() => setAdding(null)} />}
    </>
  );
});

/** The track's audio quality, and what's streamed when it isn't the original (MUSIC-23). */
function QualityBadge({ item }: { item: ItemSummary }) {
  const show = useShowAudioQuality();
  const m = useMusicState();
  const f = item.audioFormat;
  if (!show || !f) return null;
  const streamed = streamedLabel(m.stream);
  const text = audioQualityLabel(f) + (streamed ? ` → ${streamed}` : "");
  return (
    <div className="mt-2 flex min-w-0 items-center justify-center gap-1.5 text-xs text-white/60" data-testid="audio-quality">
      {isHiRes(f) && <span className="shrink-0 rounded border border-accent/60 px-1 text-[10px] font-semibold text-accent">{t("Hi-Res")}</span>}
      <span className="truncate" title={text}>
        {text}
      </span>
    </div>
  );
}

function QualityToggle() {
  const show = useShowAudioQuality();
  return (
    <label className="flex cursor-pointer items-center gap-1.5 text-xs text-white/80">
      <input type="checkbox" checked={show} onChange={(e) => setShowAudioQuality(e.target.checked)} className="accent-current" />
      {t("Show audio quality")}
    </label>
  );
}

/** Saves what's playing (the station, mix or queue: played and upcoming tracks) as a playlist. */
function SaveQueueButton({ label, className, iconClass }: { label: string; className: string; iconClass: string }) {
  const m = useMusicState();
  const [open, setOpen] = useState(false);
  if (!m.queue.entries.length) return null;
  return (
    <>
      <button onClick={() => setOpen(true)} className={className} aria-label={label} title={label}>
        <ListPlus className={iconClass} />
      </button>
      {open && (
        <SaveAsPlaylistDialog
          defaultTitle={m.source?.title || queueTitle()}
          itemIds={m.queue.entries.map((e) => e.item.id)}
          onClose={() => setOpen(false)}
        />
      )}
    </>
  );
}

/** Up next, with drag to reorder, click to jump and remove. */
export function QueueList({ dark }: { dark?: boolean }) {
  const m = useMusicState();
  const [dragKey, setDragKey] = useState<number | null>(null);
  const [overIndex, setOverIndex] = useState<number | null>(null);
  const upcoming = m.queue.entries.slice(m.queue.index + 1);
  const row = (e: Entry, i: number, isCurrent: boolean) => (
    <li
      key={e.key}
      draggable={!isCurrent}
      onDragStart={() => setDragKey(e.key)}
      onDragOver={(ev) => {
        ev.preventDefault();
        setOverIndex(Math.max(i, m.queue.index + 1));
      }}
      onDragEnd={() => {
        setDragKey(null);
        setOverIndex(null);
      }}
      onDrop={(ev) => {
        ev.preventDefault();
        // Dropped on the playing track: it goes next, not into what's been played.
        if (dragKey !== null) m.move(dragKey, Math.max(i, m.queue.index + 1));
        setDragKey(null);
        setOverIndex(null);
      }}
      className={clsx(
        "group flex items-center gap-3 px-3 py-2",
        dark ? "hover:bg-white/10" : "hover:bg-surface-2",
        isCurrent && "text-accent",
        overIndex === i && dragKey !== null && "border-t-2 border-accent",
        dragKey === e.key && "opacity-40",
      )}
    >
      {!isCurrent && (
        <GripVertical
          className="size-4 shrink-0 cursor-grab opacity-40"
          aria-hidden
        />
      )}
      <button
        onClick={() => m.jump(e.key)}
        className="flex min-w-0 flex-1 items-center gap-3 text-left"
      >
        <Art item={e.item} size={40} className="size-10" />
        <div className="min-w-0">
          <div className="flex items-center gap-1.5 truncate text-sm">
            {e.dj && (
              <span
                className="shrink-0 rounded bg-accent/20 px-1 text-[10px] font-semibold text-accent"
                title={t(djLabels[e.dj as DJMode])}
              >
                {t("DJ")}
              </span>
            )}
            <span className="truncate">{e.item.title}</span>
          </div>
          <div
            className={clsx(
              "truncate text-xs",
              dark ? "text-white/60" : "text-muted",
            )}
          >
            {artist(e.item)}
          </div>
        </div>
      </button>
      {isCurrent ? <FreshRowFavorite item={e.item} /> : <RowFavorite item={e.item} />}
      {!isCurrent && (
        <button
          onClick={() => m.remove(e.key)}
          className="rounded p-1 opacity-0 group-hover:opacity-70 hover:opacity-100 focus:opacity-100"
          aria-label={t("Remove {title} from queue", { title: e.item.title })}
        >
          <X className="size-4" />
        </button>
      )}
    </li>
  );
  return (
    <>
      <div
        className={clsx(
          "flex items-center justify-between px-3 py-2 text-xs font-semibold tracking-wider uppercase",
          dark ? "text-white/60" : "text-faint",
        )}
      >
        <span>{t("Playing from queue")}</span>
        <span className="flex items-center gap-2">
          {m.queue.index + 1} / {m.queue.entries.length}
          <SaveQueueButton label={t("Save queue as playlist")} className={clsx("rounded p-1", dark ? "hover:bg-white/10" : "hover:bg-surface-2")} iconClass="size-4" />
        </span>
      </div>
      <ul className="flex-1 overflow-y-auto pb-2">
        {m.current && row(m.current, m.queue.index, true)}
        {upcoming.length > 0 && (
          <li
            className={clsx(
              "px-3 pt-3 pb-1 text-xs",
              dark ? "text-white/60" : "text-faint",
            )}
          >
            {t("Up next")}
          </li>
        )}
        {upcoming.map((e, i) => row(e, m.queue.index + 1 + i, false))}
      </ul>
    </>
  );
}

/** Full-screen Now Playing, tinted with the artwork's colour. */
export function NowPlaying() {
  const m = useMusic();
  const track = m.current!.item;
  const color = useArtworkColor(track.images?.poster);
  const [panel, setPanel] = useState<"queue" | "lyrics" | null>(() =>
    window.matchMedia("(min-width: 1024px)").matches ? "queue" : null,
  );
  const [eqOpen, setEqOpen] = useState(false);
  const d =
    isFinite(m.duration) && m.duration > 0
      ? m.duration
      : (track.durationMs ?? 0) / 1000;

  // Actions are stable, so this subscribes once rather than on every playhead tick.
  const { setExpanded, toggle, next, prev } = useMusicActions();
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (ignoreShortcut(e)) return;
      if (e.key === "Escape") setExpanded(false);
      else if (e.key === " ") {
        e.preventDefault();
        toggle();
      } else if (e.key === "ArrowRight" && e.shiftKey) next();
      else if (e.key === "ArrowLeft" && e.shiftKey) prev();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, [setExpanded, toggle, next, prev]);

  return (
    <div
      className="on-black fixed inset-0 z-50 flex flex-col text-white transition-[background] duration-700"
      style={{
        background: `linear-gradient(160deg, ${color ?? "var(--color-immersive-start)"} 0%, var(--color-immersive) 75%)`,
      }}
      role="dialog"
      aria-label={t("Now Playing")}
    >
      <header className="flex items-center gap-2 p-4">
        <button
          onClick={() => m.setExpanded(false)}
          className="rounded-full p-2 hover:bg-white/10"
          aria-label={t("Close Now Playing")}
        >
          <ChevronDown className="size-6" />
        </button>
        <div className="min-w-0 flex-1 text-center">
          <div className="text-xs font-semibold tracking-wider text-white/70 uppercase">
            {m.source ? t("Playing from") : t("Now Playing")}
          </div>
          {m.source && (
            <div className="truncate text-sm font-medium">{m.source.title}</div>
          )}
        </div>
        <SaveQueueButton label={t("Save as playlist")} className="rounded-full p-2 hover:bg-white/10" iconClass="size-5" />
        <SleepMenu />
        <button
          onClick={() => setEqOpen(true)}
          className={clsx(
            "rounded-full p-2 hover:bg-white/10",
            m.eq.enabled && "text-accent",
          )}
          aria-label={t("Equaliser")}
          title={t("Equaliser")}
        >
          <SlidersVertical className="size-5" />
        </button>
        <button
          onClick={() => setPanel((p) => (p === "lyrics" ? null : "lyrics"))}
          className={clsx(
            "rounded-full p-2 hover:bg-white/10",
            panel === "lyrics" && "text-accent",
          )}
          aria-label={t("Lyrics")}
          aria-pressed={panel === "lyrics"}
        >
          <MicVocal className="size-5" />
        </button>
        <button
          onClick={() => setPanel((p) => (p === "queue" ? null : "queue"))}
          className={clsx(
            "rounded-full p-2 hover:bg-white/10",
            panel === "queue" && "text-accent",
          )}
          aria-label={t("Queue")}
          aria-pressed={panel === "queue"}
        >
          <ListMusic className="size-5" />
        </button>
      </header>
      <div className="flex min-h-0 flex-1 gap-8 px-6 pb-8 lg:px-12">
        <div
          className={clsx(
            "flex min-h-0 min-w-0 flex-1 flex-col items-center justify-center-safe gap-6 overflow-y-auto",
            panel && "max-lg:hidden",
          )}
        >
          <Art
            item={track}
            size={640}
            className="aspect-square w-full max-w-[max(8rem,min(32rem,calc(100dvh-24rem)))] shadow-2xl"
          />
          <div className="w-full max-w-[32rem] text-center">
            <div className="truncate text-2xl font-bold">{track.title}</div>
            <div className="mt-1 truncate text-white/70">
              {track.grandparentId ? (
                <Link
                  to="/item/$itemId"
                  params={{ itemId: String(track.grandparentId) }}
                  onClick={() => m.setExpanded(false)}
                  className="hover:underline"
                >
                  {artist(track)}
                </Link>
              ) : (
                artist(track)
              )}
              {track.parentTitle && track.parentId && (
                <>
                  {" · "}
                  <Link
                    to="/item/$itemId"
                    params={{ itemId: String(track.parentId) }}
                    onClick={() => m.setExpanded(false)}
                    className="hover:underline"
                  >
                    {track.parentTitle}
                  </Link>
                </>
              )}
            </div>
            <QualityBadge item={track} />
          </div>
          <div className="w-full max-w-[32rem]">
            <Scrubber />
            <div className="flex justify-between text-xs text-white/60 tabular-nums">
              <span>{fmtTime(m.time)}</span>
              <span>-{fmtTime(d - m.time)}</span>
            </div>
          </div>
          <Controls large />
          <div className="flex flex-wrap items-center justify-center gap-6">
            {/* The stars' thumbs down stays beside the heart however this wraps. */}
            <div className="flex items-center gap-1">
              <NowPlayingRating key={track.id} item={track} />
              <NowPlayingFavorite key={`fav-${track.id}`} item={track} />
              <NowPlayingAdd item={track} />
            </div>
            <Volume className="flex" />
            <CrossfadeSelect />
            <DJSelect />
            <QualityToggle />
          </div>
        </div>
        {panel && (
          <aside className="flex w-full flex-col overflow-hidden rounded-xl bg-black/30 lg:w-[28rem]">
            {panel === "queue" ? <QueueList dark /> : <LyricsPanel item={track} />}
          </aside>
        )}
      </div>
      {eqOpen && <EqualizerSheet onClose={() => setEqOpen(false)} />}
    </div>
  );
}

/** The playing track's stars and thumbs down, from the track's current state. */
function NowPlayingRating({ item }: { item: ItemSummary }) {
  const t = useFreshTrack(item);
  return <Rating itemId={t.id} value={t.userRating} song={t.type === "track" ? t : undefined} thumbsUp thumbClassName="hover:bg-white/10" />;
}

/** Adds the playing track to a playlist, or a new one (USER-21). */
function NowPlayingAdd({ item }: { item: ItemSummary }) {
  // The track the dialog opened for, even if the music moves on while it's open.
  const [adding, setAdding] = useState<ItemSummary | null>(null);
  return (
    <>
      <button
        onClick={() => setAdding(item)}
        className="rounded-full p-1.5 text-white/80 hover:bg-white/10 hover:text-white"
        aria-label={t("Add {title} to a playlist", { title: item.title })}
        title={t("Add to playlist")}
        data-testid="now-playing-add"
      >
        <Plus className="size-5" aria-hidden />
      </button>
      {adding && <AddToPlaylistDialog item={adding} onClose={() => setAdding(null)} />}
    </>
  );
}

/** The playing track's heart, from the track's current state. */
function NowPlayingFavorite({ item }: { item: ItemSummary }) {
  return <FavoriteButton item={useFreshTrack(item)} className="hover:bg-white/10" />;
}

/** Synced lyrics follow the music (the current line is highlighted and kept in view); plain lyrics just scroll. */
function LyricsPanel({ item }: { item: ItemSummary }) {
  const m = useMusic();
  const lyrics = useQuery({
    queryKey: ["lyrics", item.id],
    queryFn: () =>
      unwrap(
        api.GET("/items/{itemId}/lyrics", {
          params: { path: { itemId: item.id } },
        }),
      ),
    retry: false,
    staleTime: Infinity,
  });
  const ms = m.time * 1000;
  const lines = lyrics.data?.lines ?? [];
  let current = -1;
  if (lyrics.data?.synced) {
    for (let i = 0; i < lines.length; i++)
      if ((lines[i]!.timeMs ?? 0) <= ms + 250) current = i;
  }
  useEffect(() => {
    if (current >= 0)
      document
        .getElementById(`lyric-${current}`)
        ?.scrollIntoView({ block: "center", behavior: "smooth" });
  }, [current]);
  if (lyrics.isPending)
    return <p className="p-6 text-white/60">{t("Looking for lyrics…")}</p>;
  if (lyrics.isError || !lines.length)
    return <p className="p-6 text-white/60">{t("No lyrics for this track.")}</p>;
  return (
    <div className="flex-1 overflow-y-auto px-6 py-10">
      {lines.map((l, i) => (
        <p
          key={i}
          id={`lyric-${i}`}
          onClick={() => l.timeMs !== undefined && m.seek(l.timeMs / 1000)}
          className={clsx(
            "py-1.5 text-xl leading-snug font-bold transition-colors",
            lyrics.data!.synced
              ? i === current
                ? "text-white"
                : "cursor-pointer text-white/35 hover:text-white/60"
              : "text-white/85",
            !l.text && "h-4",
          )}
        >
          {l.text}
        </p>
      ))}
      <p className="mt-6 text-xs text-white/40">
        {lyrics.data!.source === "lrclib"
          ? t("Lyrics: {source}", { source: "LRCLIB" })
          : lyrics.data!.source === "sidecar"
            ? t("Lyrics: .lrc file")
            : t("Lyrics: embedded in the file")}
      </p>
    </div>
  );
}

const sleepOptions = [15, 30, 45, 60, 90];

function SleepMenu() {
  const m = useMusicState();
  const active = m.sleep !== null;
  return (
    <Menu
      label={t("Sleep timer")}
      trigger={
        <Moon
          className={clsx("size-5", active ? "text-accent" : "text-white")}
        />
      }
    >
      {active && (
        <MenuItem onClick={() => m.setSleep(null)}>
          {m.sleep === "track" ? t("Cancel sleep timer (end of track)") : t("Cancel sleep timer (on)")}
        </MenuItem>
      )}
      <MenuItem onClick={() => m.setSleep("track")}>
        {t("At the end of this track")}
      </MenuItem>
      {sleepOptions.map((n) => (
        <MenuItem key={n} onClick={() => m.setSleep(Date.now() + n * 60_000)}>
          {tn("In {count} minute", "In {count} minutes", n)}
        </MenuItem>
      ))}
    </Menu>
  );
}


const selectCls =
  "rounded-md border border-white/20 bg-black/30 px-2 py-1 text-xs text-white/80";

function CrossfadeSelect() {
  const m = useMusicState();
  return (
    <select
      value={m.crossfade}
      onChange={(e) => m.setCrossfade(Number(e.target.value))}
      aria-label={t("Crossfade")}
      className={selectCls}
      title={t("Albums played in order stay gapless")}
    >
      {[0, 2, 4, 6, 8, 12].map((s) => (
        <option key={s} value={s}>
          {s ? t("Crossfade: {seconds}s", { seconds: s }) : t("Crossfade: off")}
        </option>
      ))}
    </select>
  );
}

export const djLabels: Record<DJMode, string> = {
  wander: tk("DJ: Wander"),
  superfan: tk("DJ: Superfan"),
  deep_cuts: tk("DJ: Deep Cuts"),
  same_era: tk("DJ: Same Era"),
};
const djHelp: Record<DJMode, string> = {
  wander: tk("A similar sound, by other artists"),
  superfan: tk("More from the same artists"),
  deep_cuts: tk("The artist's tracks you play least"),
  same_era: tk("A similar sound from the same years"),
};

function DJSelect() {
  const m = useMusicState();
  return (
    <select
      value={m.dj ?? ""}
      onChange={(e) => m.setDJ((e.target.value || null) as DJMode | null)}
      aria-label={t("DJ")}
      className={selectCls}
      title={m.dj ? t(djHelp[m.dj]) : t("A DJ weaves a track in every few songs")}
    >
      <option value="">{t("DJ: off")}</option>
      {(Object.keys(djLabels) as DJMode[]).map((k) => (
        <option key={k} value={k}>
          {t(djLabels[k])}
        </option>
      ))}
    </select>
  );
}

