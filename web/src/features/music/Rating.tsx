import { useMutation, useQueryClient } from "@tanstack/react-query";
import { clsx } from "clsx";
import { Star, ThumbsDown, ThumbsUp } from "lucide-react";
import { useState, type MouseEvent } from "react";
import { api, unwrap } from "@/api/client";
import { locale, t, tn } from "@/i18n";
import { useMusicActions } from "../player/MusicPlayer";

/** A rating from here up (3.5 stars) and a thumbs down take each other back, as on the server. */
const TOP_RATING = 7;

type Song = { id: number; title: string; disliked?: boolean; liked?: boolean };

/** Everything that may show a thumbs up or down (or what one clears) loads again. */
function useRefreshThumbs() {
  const qc = useQueryClient();
  return () => {
    void qc.invalidateQueries({ queryKey: ["items"] });
    void qc.invalidateQueries({ queryKey: ["libraries"] });
    void qc.invalidateQueries({ queryKey: ["playlists"] });
    void qc.invalidateQueries({ queryKey: ["search"] });
    // Mixes and samplers are held for a while, and these are generated lists that lose the song.
    void qc.invalidateQueries({ queryKey: ["music"] });
  };
}

/**
 * Gives a song, film or show a thumbs down or takes it back (MUSIC-25, USER-21); an episode's
 * goes on its show. Everything that shows it refreshes once the server has it, the heart, thumbs
 * up and high stars it clears included, and a station moves on from a song.
 */
export function useSetDisliked() {
  const refresh = useRefreshThumbs();
  const music = useMusicActions();
  return useMutation({
    mutationFn: ({ itemId, on }: { itemId: number; on: boolean }) =>
      on
        ? unwrap(api.PUT("/items/{itemId}/dislike", { params: { path: { itemId } } }))
        : unwrap(api.DELETE("/items/{itemId}/dislike", { params: { path: { itemId } } })),
    onSuccess: (_, { itemId, on }) => {
      refresh();
      if (on) music.thumbsDown(itemId);
    },
  });
}

/**
 * Gives a song, film or show a thumbs up or takes it back (USER-21): liked, not a favourite. It
 * steers suggestions, radios and mixes, and takes back a thumbs down.
 */
export function useSetLiked() {
  const refresh = useRefreshThumbs();
  return useMutation({
    mutationFn: ({ itemId, on }: { itemId: number; on: boolean }) =>
      on
        ? unwrap(api.PUT("/items/{itemId}/like", { params: { path: { itemId } } }))
        : unwrap(api.DELETE("/items/{itemId}/like", { params: { path: { itemId } } })),
    onSuccess: refresh,
  });
}

/** The thumbs up, filled when it's given; pressing it again takes it back. */
export function ThumbsUpButton({
  title,
  on,
  onToggle,
  size = "md",
  className,
}: {
  title: string;
  on: boolean;
  onToggle: () => void;
  size?: "xs" | "sm" | "md";
  className?: string;
}) {
  const px = size === "xs" ? "size-3.5" : size === "sm" ? "size-4" : "size-5";
  return (
    <button
      type="button"
      onClick={(e: MouseEvent) => {
        e.preventDefault();
        e.stopPropagation();
        onToggle();
      }}
      aria-pressed={on}
      aria-label={on ? t("Take back thumbs up: {title}", { title }) : t("Thumbs up: {title}", { title })}
      title={on ? t("Take back thumbs up") : t("Thumbs up")}
      data-testid="thumbs-up"
      data-liked={on}
      className={clsx(
        "shrink-0 rounded-full transition-colors",
        size === "md" ? "p-1.5 hover:bg-surface-3" : "p-0.5",
        on ? "text-accent" : "text-muted hover:text-text",
        className,
      )}
    >
      <ThumbsUp className={clsx(px, on && "fill-current")} aria-hidden />
    </button>
  );
}

/**
 * A thumbs up and a thumbs down side by side for a song, film or show (USER-21): they take each
 * other back, show at once and revert if the server refuses. A film's or show's thumbs down stops
 * it being suggested; it stays in its library.
 */
export function Thumbs({
  itemId,
  title,
  liked,
  disliked,
  size = "md",
  className,
  buttonClassName,
}: {
  itemId: number;
  title: string;
  liked?: boolean;
  disliked?: boolean;
  size?: "xs" | "sm" | "md";
  className?: string;
  buttonClassName?: string;
}) {
  const setLiked = useSetLiked();
  const setDisliked = useSetDisliked();
  const server = `${!!liked}|${!!disliked}`;
  const [state, setState] = useState({ up: !!liked, down: !!disliked });
  const [seen, setSeen] = useState(server);
  if (seen !== server) {
    setSeen(server);
    setState({ up: !!liked, down: !!disliked });
  }
  const press = (which: "up" | "down") => {
    const before = state;
    const on = !state[which];
    setState(which === "up" ? { up: on, down: on ? false : state.down } : { down: on, up: on ? false : state.up });
    (which === "up" ? setLiked : setDisliked).mutate({ itemId, on }, { onError: () => setState(before) });
  };
  return (
    <div className={clsx("flex items-center gap-0.5", className)} data-testid="thumbs">
      <ThumbsUpButton title={title} on={state.up} onToggle={() => press("up")} size={size} className={buttonClassName} />
      <ThumbsDownButton title={title} on={state.down} onToggle={() => press("down")} size={size} className={buttonClassName} />
    </div>
  );
}

/** A song's thumbs down as it shows: the change shows at once and reverts if the server refuses it. */
function useThumbsDown(song?: Song) {
  const setDisliked = useSetDisliked();
  const value = !!song?.disliked;
  const [on, setOn] = useState(value);
  // A new value from the server (a refetch) replaces the local one.
  const [seen, setSeen] = useState(value);
  if (seen !== value) {
    setSeen(value);
    setOn(value);
  }
  const toggle = (onError: () => void) => {
    if (!song) return;
    const next = !on;
    setOn(next);
    setDisliked.mutate(
      { itemId: song.id, on: next },
      {
        onError: () => {
          setOn(!next);
          onError();
        },
      },
    );
  };
  return { on, setOn, toggle };
}

/** A song's thumbs up as it shows (USER-21), as useThumbsDown. */
function useThumbsUp(song?: Song) {
  const setLiked = useSetLiked();
  const value = !!song?.liked;
  const [on, setOn] = useState(value);
  const [seen, setSeen] = useState(value);
  if (seen !== value) {
    setSeen(value);
    setOn(value);
  }
  const toggle = (onError: () => void) => {
    if (!song) return;
    const next = !on;
    setOn(next);
    setLiked.mutate(
      { itemId: song.id, on: next },
      {
        onError: () => {
          setOn(!next);
          onError();
        },
      },
    );
  };
  return { on, setOn, toggle };
}

/** The thumbs down itself, filled when it's given; pressing it again takes it back. */
export function ThumbsDownButton({
  title,
  on,
  onToggle,
  size = "md",
  className,
}: {
  title: string;
  on: boolean;
  onToggle: () => void;
  size?: "xs" | "sm" | "md";
  className?: string;
}) {
  const px = size === "xs" ? "size-3.5" : size === "sm" ? "size-4" : "size-5";
  return (
    <button
      type="button"
      onClick={(e: MouseEvent) => {
        // Works inside a row's link.
        e.preventDefault();
        e.stopPropagation();
        onToggle();
      }}
      aria-pressed={on}
      aria-label={on ? t("Take back thumbs down: {title}", { title }) : t("Thumbs down: {title}", { title })}
      title={on ? t("Take back thumbs down") : t("Thumbs down")}
      data-testid="thumbs-down"
      data-disliked={on}
      className={clsx(
        "shrink-0 rounded-full transition-colors",
        size === "md" ? "p-1.5 hover:bg-surface-3" : "p-0.5",
        on ? "text-accent" : "text-muted hover:text-text",
        className,
      )}
    >
      <ThumbsDown className={clsx(px, on && "fill-current")} aria-hidden />
    </button>
  );
}

/**
 * Five stars with halves (0–10 on the server, MUSIC-11). Clicking the current value clears it.
 * The change shows at once and reverts if the server refuses it. A song also gets its thumbs down,
 * and a high rating and a thumbs down clear each other at once here (the heart follows its refetch).
 */
export function Rating({
  itemId,
  save,
  value,
  size = "md",
  label = t("Your rating"),
  className,
  testId,
  onChange,
  song,
  row,
  thumbClassName,
  thumbsUp,
}: {
  /** The library item rated (PUT /items/{itemId}/rating), unless save is given. */
  itemId?: number;
  /** Saves the rating somewhere else (a film or series on demand). */
  save?: (rating: number | null) => Promise<unknown>;
  value?: number;
  size?: "xs" | "sm" | "md";
  /** The group's accessible name, or a function of the current value. */
  label?: string | ((value?: number) => string);
  className?: string;
  testId?: string;
  /** Called once the server has saved a new value. */
  onChange?: (value: number | null) => void;
  /** When rating a song: adds the thumbs-down control, after the stars. */
  song?: Song;
  /** In a song row: the thumbs down shows on hover, and in place of the stars once it's given. */
  row?: boolean;
  thumbClassName?: string;
  /** With song: a thumbs up too, before the thumbs down (Now Playing, USER-21). */
  thumbsUp?: boolean;
}) {
  const qc = useQueryClient();
  const thumbs = useThumbsDown(song);
  const up = useThumbsUp(song);
  const [hover, setHover] = useState<number | null>(null);
  const [local, setLocal] = useState<number | undefined>(value);
  // A new value from the server (a refetch) replaces the local one.
  const [seen, setSeen] = useState(value);
  if (seen !== value) {
    setSeen(value);
    setLocal(value);
  }
  const rate = useMutation({
    mutationFn: (rating: number | null) =>
      save
        ? save(rating)
        : unwrap(
            api.PUT("/items/{itemId}/rating", {
              params: { path: { itemId: itemId ?? 0 } },
              body: { rating },
            }),
          ),
    onSuccess: () => {
      if (save) return;
      void qc.invalidateQueries({ queryKey: ["items"] });
      // Library grids and lists (Songs, My rating sort, Rated 4★+) show it too.
      void qc.invalidateQueries({ queryKey: ["libraries"] });
      // So do playlists and search results, whose rows a rating from the player bar can change.
      void qc.invalidateQueries({ queryKey: ["playlists"] });
      void qc.invalidateQueries({ queryKey: ["search"] });
    },
  });
  const set = (next: number | null) => {
    const before = local;
    const dislikedBefore = thumbs.on;
    setLocal(next ?? undefined);
    if ((next ?? 0) >= TOP_RATING) thumbs.setOn(false);
    rate.mutate(next, {
      onError: () => {
        setLocal(before);
        thumbs.setOn(dislikedBefore);
      },
      onSuccess: () => onChange?.(next),
    });
  };
  const toggleThumb = () => {
    const before = local;
    const upBefore = up.on;
    if (!thumbs.on && (local ?? 0) >= TOP_RATING) setLocal(undefined);
    if (!thumbs.on) up.setOn(false);
    thumbs.toggle(() => {
      setLocal(before);
      up.setOn(upBefore);
    });
  };
  const toggleUp = () => {
    const downBefore = thumbs.on;
    if (!up.on) thumbs.setOn(false);
    up.toggle(() => thumbs.setOn(downBefore));
  };
  const shown = hover ?? local ?? 0;
  const px = size === "xs" ? "size-3" : size === "sm" ? "size-4" : "size-5";
  const stars = (
    <div
      // A given thumbs down takes the row's stars' place; they keep their room so columns line up,
      // except on a phone, where rows have no room for stars.
      className={clsx("flex shrink-0 items-center", !song && className, row && thumbs.on && "invisible max-sm:hidden")}
      onMouseLeave={() => setHover(null)}
      role="radiogroup"
      aria-label={typeof label === "function" ? label(local) : label}
      data-testid={testId}
      data-rating={local ?? 0}
      onKeyDown={(e) => {
        // Arrow keys move in half stars.
        if (e.key !== "ArrowLeft" && e.key !== "ArrowRight") return;
        e.preventDefault();
        e.stopPropagation();
        const next = Math.min(
          10,
          Math.max(0, (local ?? 0) + (e.key === "ArrowRight" ? 1 : -1)),
        );
        set(next || null);
      }}
    >
      {[1, 2, 3, 4, 5].map((n) => {
        const full = shown >= n * 2;
        const half = !full && shown >= n * 2 - 1;
        return (
          <button
            key={n}
            type="button"
            className={clsx("relative", size === "xs" ? "p-px" : "p-0.5")}
            aria-label={tn("{count} star", "{count} stars", n)}
            role="radio"
            aria-checked={(local ?? 0) >= n * 2}
            onMouseMove={(e) => {
              const r = e.currentTarget.getBoundingClientRect();
              setHover(e.clientX - r.left < r.width / 2 ? n * 2 - 1 : n * 2);
            }}
            onClick={(e) => {
              e.preventDefault();
              e.stopPropagation();
              // Where the click landed (works for taps too, which have no hover).
              const r = e.currentTarget.getBoundingClientRect();
              const v =
                e.clientX > 0
                  ? e.clientX - r.left < r.width / 2
                    ? n * 2 - 1
                    : n * 2
                  : (hover ?? n * 2);
              set(v === local ? null : v);
            }}
          >
            {/* The outline and the fill share one box so a half star is exactly half the glyph. */}
            <span className={clsx("relative block", px)}>
              <Star className={clsx(px, "block text-faint")} aria-hidden />
              {(full || half) && (
                <Star
                  data-fill={half ? "half" : "full"}
                  className={clsx(px, "absolute inset-0 block fill-accent text-accent")}
                  style={half ? { clipPath: "inset(0 50% 0 0)" } : undefined}
                  aria-hidden
                />
              )}
            </span>
          </button>
        );
      })}
    </div>
  );
  if (!song) return stars;
  return (
    <div className={clsx("flex shrink-0 items-center gap-0.5", className)}>
      {stars}
      {thumbsUp && <ThumbsUpButton title={song.title} on={up.on} onToggle={toggleUp} size={size} className={thumbClassName} />}
      <ThumbsDownButton
        title={song.title}
        on={thumbs.on}
        onToggle={toggleThumb}
        size={size}
        className={clsx(
          row && !thumbs.on && "opacity-0 group-hover:opacity-100 focus-visible:opacity-100 [@media(hover:none)]:opacity-100",
          thumbClassName,
        )}
      />
    </div>
  );
}

/**
 * A track row's rating: small stars you can click (halves on the left half of a star; the
 * current value again clears it). Unrated rows show faint outline stars only on hover or
 * focus, so rows stay tidy. A song with a thumbs down shows that instead, on a phone too, where
 * className usually hides the stars (it's one small icon). The row needs the `group` class.
 */
export function RowRating({ item, className }: { item: Song & { userRating?: number }; className?: string }) {
  const [rated, setRated] = useState(false);
  return (
    <div
      className={clsx(
        "shrink-0 transition-opacity",
        !rated && !item.userRating && !item.disliked && "opacity-0 group-hover:opacity-100 focus-within:opacity-100 [@media(hover:none)]:opacity-40",
        !item.disliked && className,
      )}
    >
      <Rating
        itemId={item.id}
        value={item.userRating}
        size="xs"
        label={(v) => (v ? tn("Rated {count} star: {title}", "Rated {count} stars: {title}", v / 2, { title: item.title }) : t("Rate {title}", { title: item.title }))}
        testId="row-rating"
        song={item}
        row
        onChange={() => setRated(true)}
      />
    </div>
  );
}

/**
 * The person's rating as five small read-only stars (halves included), for track rows and cards.
 * Renders nothing when unrated, so rows stay tidy.
 */
export function RatingStars({ value, className, label, testId = "row-rating" }: { value?: number; className?: string; label?: string; testId?: string }) {
  if (!value) return null;
  const stars = value / 2;
  return (
    <span
      className={clsx("inline-flex shrink-0 items-center", className)}
      role="img"
      aria-label={label ?? tn("Rated {count} star", "Rated {count} stars", stars)}
      data-testid={testId}
      data-rating={value}
    >
      {[1, 2, 3, 4, 5].map((n) => {
        const full = value >= n * 2;
        const half = !full && value >= n * 2 - 1;
        return (
          <span key={n} className="relative block size-3">
            <Star className="block size-3 text-faint/60" aria-hidden />
            {(full || half) && (
              <Star
                className="absolute inset-0 block size-3 fill-accent text-accent"
                style={half ? { clipPath: "inset(0 50% 0 0)" } : undefined}
                aria-hidden
              />
            )}
          </span>
        );
      })}
    </span>
  );
}

/** "4.2" for an average of 8.4 out of 10. */
export const starsText = (v: number) => (v / 2).toLocaleString(locale(), { minimumFractionDigits: 1, maximumFractionDigits: 1 });

/** Everyone's ratings combined, compact: "★ 4.2 (7)". Nothing when nobody rated it. */
export function CommunityScore({ rating, className }: { rating?: { average: number; count: number }; className?: string }) {
  if (!rating?.count) return null;
  return (
    <span
      className={clsx("inline-flex shrink-0 items-center gap-0.5 text-xs text-muted tabular-nums", className)}
      title={tn("Community rating {rating} from {count} rating", "Community rating {rating} from {count} ratings", rating.count, { rating: starsText(rating.average) })}
      aria-label={tn("Community rating {rating} from {count} rating", "Community rating {rating} from {count} ratings", rating.count, { rating: starsText(rating.average) })}
      data-testid="community-score"
    >
      <Star className="size-3 fill-current" aria-hidden />
      {starsText(rating.average)} ({rating.count.toLocaleString(locale())})
    </span>
  );
}
