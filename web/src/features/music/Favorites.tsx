import { useQuery } from "@tanstack/react-query";
import { Link } from "@tanstack/react-router";
import { clsx } from "clsx";
import { Play, Shuffle } from "lucide-react";
import { useState } from "react";
import type { ItemSummary } from "@/api/types";
import { Alert, Button, Spinner } from "@/components/ui";
import { t, tk, tn } from "@/i18n";
import { ItemMenu } from "../browse/ItemMenu";
import { Poster } from "../browse/Poster";
import { formatTrackTime, subtitleFor } from "../browse/format";
import { useMusicState } from "../player/MusicPlayer";
import { RowFavorite } from "../browse/Favorite";
import { type FavoriteKind, type FavoriteSource, favoritesQuery, SectionHeader } from "./MusicHome";
import { TrackRadioButton } from "./RadioButtons";
import { CommunityScore, RatingStars, RowRating } from "./Rating";

const tabs: { kind: FavoriteKind; label: string }[] = [
  { kind: "track", label: tk("Songs") },
  { kind: "album", label: tk("Albums") },
  { kind: "artist", label: tk("Artists") },
];

const sources: { source: FavoriteSource; label: string }[] = [
  { source: "hearts", label: tk("Favourites") },
  { source: "rated", label: tk("Rated 4★+") },
];

/**
 * Favourites: the person's favourite songs, albums and artists (the heart), newest first, or
 * what they rated 4★ or more. Favourite songs play or shuffle as a list.
 */
export function FavoritesPage({ libraryId, name }: { libraryId: number; name: string }) {
  const [kind, setKind] = useState<FavoriteKind>("track");
  const [source, setSource] = useState<FavoriteSource>("hearts");
  const list = useQuery(favoritesQuery(libraryId, kind, 500, source));
  const music = useMusicState();
  const items = list.data?.items ?? [];
  const playSource = source === "hearts" ? t("Favourite songs") : t("Rated 4★+");
  return (
    <div className="p-6 lg:p-8">
      <SectionHeader libraryId={libraryId} name={name} title={kind === "track" && source === "hearts" ? t("Favourite songs") : t("Favourites")}>
        {list.data && (
          <span className="text-sm text-muted">
            {source === "hearts"
              ? tn("{count} favourite", "{count} favourites", list.data.total)
              : t("{count} rated 4★ or more", { count: list.data.total })}
          </span>
        )}
      </SectionHeader>
      <div className="mb-6 flex flex-wrap items-center gap-3">
        <div className="flex rounded-md bg-surface-2 p-0.5 text-sm" role="tablist" aria-label={t("Which favourites")}>
          {sources.map((s) => (
            <button
              key={s.source}
              role="tab"
              aria-selected={source === s.source}
              onClick={() => setSource(s.source)}
              className={clsx("rounded px-3 py-1", source === s.source ? "bg-surface-3 text-text" : "text-muted hover:text-text")}
            >
              {t(s.label)}
            </button>
          ))}
        </div>
        <div className="flex rounded-md bg-surface-2 p-0.5 text-sm" role="tablist" aria-label={t("Favourites")}>
          {tabs.map((k) => (
            <button
              key={k.kind}
              role="tab"
              aria-selected={kind === k.kind}
              onClick={() => setKind(k.kind)}
              className={clsx("rounded px-3 py-1", kind === k.kind ? "bg-surface-3 text-text" : "text-muted hover:text-text")}
            >
              {t(k.label)}
            </button>
          ))}
        </div>
        {kind === "track" && items.length > 0 && (
          <div className="flex gap-2">
            <Button size="sm" variant="primary" onClick={() => music.play(items, 0, { source: playSource })}>
              <Play className="size-4 fill-current" /> {t("Play")}
            </Button>
            <Button size="sm" onClick={() => music.play(items, 0, { shuffle: true, source: playSource })}>
              <Shuffle className="size-4" /> {t("Shuffle")}
            </Button>
          </div>
        )}
      </div>
      {list.isPending && <Spinner />}
      {list.isError && <Alert tone="error">{list.error.message}</Alert>}
      {list.data && items.length === 0 && (
        <p className="text-muted">
          {source === "hearts"
            ? kind === "track"
              ? t("Nothing here yet. Songs you heart show up here; tap the heart on a page, a song or in Now Playing.")
              : kind === "album"
                ? t("Nothing here yet. Albums you heart show up here; tap the heart on a page, a song or in Now Playing.")
                : t("Nothing here yet. Artists you heart show up here; tap the heart on a page, a song or in Now Playing.")
            : kind === "track"
              ? t("Nothing here yet. Songs you rate 4 stars or more show up here; rate with the stars on a page or in Now Playing.")
              : kind === "album"
                ? t("Nothing here yet. Albums you rate 4 stars or more show up here; rate with the stars on a page or in Now Playing.")
                : t("Nothing here yet. Artists you rate 4 stars or more show up here; rate with the stars on a page or in Now Playing.")}
        </p>
      )}
      {kind === "track" && items.length > 0 && (
        <ol className="divide-y divide-border rounded-lg border border-border bg-surface" data-testid="favorite-tracks">
          {items.map((t, i) => (
            <li key={t.id} className="group flex items-center gap-3 px-3 py-2 hover:bg-surface-2">
              <button
                type="button"
                onClick={() => music.play(items, i, { source: playSource })}
                className={clsx("flex min-w-0 flex-1 items-center gap-3 text-left", music.current?.item.id === t.id && "text-accent")}
              >
                <span className="w-10 shrink-0">
                  <Poster item={t} shape="square" width={80} compact />
                </span>
                <span className="min-w-0 flex-1">
                  <span className={clsx("block truncate text-sm", !t.available && "text-faint line-through")}>{t.title}</span>
                  <span className="block truncate text-xs text-muted">{subtitleFor(t)}</span>
                </span>
              </button>
              <CommunityScore rating={t.communityRating} className="hidden sm:inline-flex" />
              <RowFavorite item={t} />
              <RowRating item={t} className="max-sm:hidden" />
              <TrackRadioButton item={t} />
              <span className="w-12 shrink-0 text-right text-sm text-muted tabular-nums max-sm:hidden">{formatTrackTime(t.durationMs)}</span>
              <ItemMenu item={t} />
            </li>
          ))}
        </ol>
      )}
      {kind !== "track" && items.length > 0 && (
        <ul className="grid grid-cols-[repeat(auto-fill,minmax(140px,1fr))] gap-x-4 gap-y-6" data-testid={`favorite-${kind}s`}>
          {items.map((it) => (
            <FavoriteCard key={it.id} it={it} />
          ))}
        </ul>
      )}
    </div>
  );
}

function FavoriteCard({ it }: { it: ItemSummary }) {
  return (
    <li>
      <Link to="/item/$itemId" params={{ itemId: String(it.id) }} className="group block">
        <Poster item={it} shape="square" className="group-hover:ring-2 group-hover:ring-accent" />
        <div className="mt-2 truncate text-sm font-medium">{it.title}</div>
        <div className="truncate text-xs text-muted">{subtitleFor(it)}</div>
        <div className="mt-0.5 flex items-center gap-2">
          <RatingStars value={it.userRating} />
          <CommunityScore rating={it.communityRating} />
        </div>
      </Link>
    </li>
  );
}
