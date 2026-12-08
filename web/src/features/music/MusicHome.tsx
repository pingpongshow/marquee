import { useMutation, useQuery } from "@tanstack/react-query";
import { Link } from "@tanstack/react-router";
import { clsx } from "clsx";
import {
  CalendarDays,
  ChevronLeft,
  ChevronRight,
  Disc3,
  Guitar,
  Heart,
  ListMusic,
  Loader2,
  Mic2,
  Music2,
  Palette,
  Radio,
  Shuffle,
  Sparkles,
  Ticket,
} from "lucide-react";
import type { ReactNode } from "react";
import { api, unwrap } from "@/api/client";
import { meQuery, playlistsQuery, useMuseOn } from "@/api/queries";
import type { ItemSummary } from "@/api/types";
import { Alert, Spinner } from "@/components/ui";
import { locale, t, tk, tn } from "@/i18n";
import { Poster } from "../browse/Poster";
import { subtitleFor } from "../browse/format";
import { fetchHubs, hubsKey } from "../browse/watched";
import { useMusicActions } from "../player/MusicPlayer";
import { PlaylistMosaic } from "../playlists/PlaylistMosaic";
import { SharedIcon, sharedByText } from "../playlists/Sharing";
import {
  AnalysisNote,
  BrowseMoodsAndStyles,
  MixCard,
  MusePanel,
  StationChips,
  useAlbumFacets,
  useMixes,
  useMusicStatus,
} from "./Discover";
import { useInTownOn } from "./InTown";
import { RatingStars } from "./Rating";
import { RecapCard } from "./RecapCard";
import { useRadio } from "./useRadio";

/** Pages behind the music home's Library list (/library/{id}/{section}). */
export type MusicSection = "artists" | "albums" | "songs" | "playlists" | "genres" | "decades" | "moods" | "muse" | "favorites";
export const musicSectionTitles: Record<MusicSection, string> = {
  artists: tk("Artists"),
  albums: tk("Albums"),
  songs: tk("Songs"),
  playlists: tk("Playlists"),
  genres: tk("Genres"),
  decades: tk("Decades"),
  moods: tk("Moods & Styles"),
  muse: tk("Muse & Stations"),
  favorites: tk("Favourites"),
};
export const isMusicSection = (s: unknown): s is MusicSection => typeof s === "string" && s in musicSectionTitles;

const countQuery = (libraryId: number, type: "artist" | "album" | "track") => ({
  queryKey: ["libraries", libraryId, "count", type],
  queryFn: () =>
    unwrap(api.GET("/libraries/{libraryId}/items", { params: { path: { libraryId }, query: { type, limit: 1 } } })).then((p) => p.total),
  staleTime: 60_000,
});

/** "Rated 4★+": what the person rated 4 stars or more. */
export const FAVORITE_RATING = 8;

export type FavoriteKind = "track" | "album" | "artist";
/** hearts: the person's favourites (the heart), newest first. rated: rated 4★ or more, best first. */
export type FavoriteSource = "hearts" | "rated";

/**
 * The person's favourites of one type in a library. Keyed under "items" so a heart or rating
 * changed anywhere (which invalidates "items") refreshes it.
 */
export function favoritesQuery(libraryId: number, type: FavoriteKind, limit = 500, source: FavoriteSource = "hearts") {
  return {
    queryKey: ["items", "favorites", libraryId, type, limit, source],
    queryFn: () =>
      unwrap(
        api.GET("/libraries/{libraryId}/items", {
          params: {
            path: { libraryId },
            query:
              source === "hearts"
                ? { type, sort: "-favorited", favorites: true, limit }
                : { type, sort: "-myRating", minMyRating: FAVORITE_RATING, limit },
          },
        }),
      ),
    staleTime: 30_000,
  };
}

/** A round icon button with a small label, Plexamp style. */
function QuickAction({ icon, label, onClick, to, inTown, busy }: { icon: ReactNode; label: string; onClick?: () => void; to?: { libraryId: number; section: MusicSection }; inTown?: boolean; busy?: boolean }) {
  const inner = (
    <>
      <span className="flex size-12 items-center justify-center rounded-full bg-surface-2 text-text transition-colors group-hover:bg-accent group-hover:text-on-accent [&>svg]:size-5">
        {busy ? <Loader2 className="animate-spin" /> : icon}
      </span>
      <span className="text-xs text-muted group-hover:text-text">{label}</span>
    </>
  );
  const cls = "group flex w-20 flex-col items-center gap-1.5 disabled:opacity-50";
  if (inTown)
    return (
      <Link to="/in-town" search={{}} className={clsx(cls, "ml-auto")}>
        {inner}
      </Link>
    );
  return to ? (
    <Link to="/library/$libraryId/$section" params={{ libraryId: String(to.libraryId), section: to.section }} className={cls}>
      {inner}
    </Link>
  ) : (
    <button type="button" onClick={onClick} disabled={busy} className={cls}>
      {inner}
    </button>
  );
}

/** A horizontal shelf with a "See all" link. */
function Shelf({ title, seeAll, children, testId }: { title: string; seeAll?: ReactNode; children: ReactNode; testId?: string }) {
  return (
    <section data-testid={testId} aria-label={title}>
      <div className="mb-3 flex items-baseline gap-3">
        <h2 className="text-lg font-semibold">{title}</h2>
        {seeAll && <span className="ml-auto text-sm text-muted hover:text-text">{seeAll}</span>}
      </div>
      <ul className="flex gap-4 overflow-x-auto overflow-y-hidden overscroll-x-contain pb-2">{children}</ul>
    </section>
  );
}

function ItemCard({ it }: { it: ItemSummary }) {
  return (
    <li className="w-36 shrink-0">
      <Link to="/item/$itemId" params={{ itemId: String(it.id) }} className="group block">
        <Poster item={it} shape="square" width={180} className="group-hover:ring-2 group-hover:ring-accent" />
        <div className="mt-2 truncate text-sm font-medium">{it.title}</div>
        <div className="truncate text-xs text-muted">{subtitleFor(it)}</div>
      </Link>
    </li>
  );
}

function SeeAll({ libraryId, section, sort }: { libraryId: number; section: MusicSection; sort?: "-added" | "-viewed" }) {
  return (
    <Link to="/library/$libraryId/$section" params={{ libraryId: String(libraryId), section }} search={{ sort }}>
      {t("See all")}
    </Link>
  );
}

/** The artists this person plays most (all time) in this library, at most 20. */
function useTopArtists(libraryId: number) {
  const me = useQuery(meQuery);
  return useQuery({
    queryKey: ["music", "top-artists", libraryId, me.data?.id],
    enabled: !!me.data,
    queryFn: async () => {
      const [stats, recent] = await Promise.all([
        unwrap(api.GET("/stats", { params: { query: { days: 0, limit: 30, userId: me.data!.id } } })),
        unwrap(api.GET("/libraries/{libraryId}/items", { params: { path: { libraryId }, query: { type: "artist", sort: "-viewed", limit: 200 } } })),
      ]);
      const byId = new Map(recent.items.map((a) => [a.id, a]));
      return stats.artists.flatMap((a) => (a.id && byId.get(a.id) ? [byId.get(a.id)!] : [])).slice(0, 20);
    },
    staleTime: 60_000,
  });
}

/** Library radio and a random 200 tracks, from the quick actions. */
function useShuffleAll(libraryId: number) {
  const music = useMusicActions();
  return useMutation({
    mutationFn: () =>
      unwrap(api.GET("/libraries/{libraryId}/items", { params: { path: { libraryId }, query: { type: "track", sort: "random", limit: 200 } } })),
    onSuccess: (p) => p.items.length && music.play(p.items, 0, { source: t("Shuffle All") }),
  });
}

function LibraryRow({ icon, title, count, libraryId, section }: { icon: ReactNode; title: string; count?: number; libraryId: number; section: MusicSection }) {
  return (
    <li>
      <Link
        to="/library/$libraryId/$section"
        params={{ libraryId: String(libraryId), section }}
        className="flex items-center gap-4 px-4 py-3 hover:bg-surface-2 [&>svg:first-child]:size-5 [&>svg:first-child]:text-accent"
      >
        {icon}
        <span className="flex-1 font-medium">{title}</span>
        {count !== undefined && <span className="text-sm text-muted tabular-nums">{count.toLocaleString(locale())}</span>}
        <ChevronRight className="size-4 text-faint" aria-hidden />
      </Link>
    </li>
  );
}

/** Music library home (MUSIC-15): quick actions, shelves of what's yours, then the Library list. */
export function MusicHome({ libraryId, name }: { libraryId: number; name: string }) {
  const { ready, status } = useMusicStatus();
  const radio = useRadio();
  const shuffle = useShuffleAll(libraryId);
  const hubs = useQuery({ queryKey: hubsKey, queryFn: fetchHubs });
  const played = hubs.data?.find((h) => h.id === `played-${libraryId}`)?.items ?? [];
  const added = useQuery({
    queryKey: ["libraries", libraryId, "items", "recent-albums"],
    queryFn: () => unwrap(api.GET("/libraries/{libraryId}/items", { params: { path: { libraryId }, query: { type: "album", sort: "-added", limit: 20 } } })),
  });
  const mixes = useMixes(libraryId);
  const playlists = useQuery(playlistsQuery("audio"));
  const top = useTopArtists(libraryId);
  const facets = useAlbumFacets(libraryId);
  const artists = useQuery(countQuery(libraryId, "artist"));
  const albums = useQuery(countQuery(libraryId, "album"));
  const songs = useQuery(countQuery(libraryId, "track"));
  const favTracks = useQuery(favoritesQuery(libraryId, "track", 20));
  const favAlbums = useQuery(favoritesQuery(libraryId, "album", 12));
  const favArtists = useQuery(favoritesQuery(libraryId, "artist", 12));
  const error = radio.error ?? shuffle.error;
  const inTownOn = useInTownOn();
  const museOn = useMuseOn();

  return (
    <div className="space-y-10 p-6 lg:p-8">
      <div className="flex flex-wrap items-center gap-4">
        <h1 className="text-2xl font-bold">{name}</h1>
        <a href="#music-library" className="ml-auto text-sm text-muted hover:text-text lg:hidden">
          {t("Library")}
        </a>
      </div>

      <div className="space-y-3">
        <div className="flex flex-wrap gap-2" role="group" aria-label={t("Quick actions")}>
          {ready && <QuickAction icon={<Radio />} label={t("Library Radio")} busy={radio.isPending} onClick={() => radio.mutate({ seed: "library", libraryId })} />}
          <QuickAction icon={<Shuffle />} label={t("Shuffle All")} busy={shuffle.isPending} onClick={() => shuffle.mutate()} />
          <QuickAction icon={<ListMusic />} label={t("Playlists")} to={{ libraryId, section: "playlists" }} />
          {ready && museOn && <QuickAction icon={<Sparkles />} label="Muse" to={{ libraryId, section: "muse" }} />}
          {inTownOn && <QuickAction icon={<Ticket />} label={t("In Town")} inTown />}
        </div>
        {error && <Alert tone="error">{error.message}</Alert>}
        <AnalysisNote />
      </div>

      {played.length > 0 && (
        <Shelf title={t("Recently Played")} testId="shelf-played" seeAll={<SeeAll libraryId={libraryId} section="albums" sort="-viewed" />}>
          {played.map((it) => <ItemCard key={it.id} it={it} />)}
        </Shelf>
      )}
      {!!mixes.data?.length && (
        <Shelf title={t("Mixes for You")} testId="shelf-mixes" seeAll={ready && <SeeAll libraryId={libraryId} section="muse" />}>
          {mixes.data.map((m) => <MixCard key={m.id} mix={m} />)}
        </Shelf>
      )}
      <RecapCard />
      {!!added.data?.items.length && (
        <Shelf title={t("Recently Added")} testId="shelf-added" seeAll={<SeeAll libraryId={libraryId} section="albums" sort="-added" />}>
          {added.data.items.map((it) => <ItemCard key={it.id} it={it} />)}
        </Shelf>
      )}
      {!!playlists.data?.length && (
        <Shelf title={t("Your Playlists")} testId="shelf-playlists" seeAll={<SeeAll libraryId={libraryId} section="playlists" />}>
          {playlists.data.map((p) => (
            <li key={p.id} className="w-36 shrink-0">
              <Link to="/playlist/$playlistId" params={{ playlistId: String(p.id) }} className="group block">
                <PlaylistMosaic playlist={p} size={180} className="group-hover:ring-2 group-hover:ring-accent" />
                <div className="mt-2 flex items-center gap-1.5">
                  <span className="truncate text-sm font-medium">{p.title}</span>
                  <SharedIcon playlist={p} />
                </div>
                <div className="truncate text-xs text-muted">{p.readOnly ? sharedByText(p) : tn("{count} track", "{count} tracks", p.itemCount)}</div>
              </Link>
            </li>
          ))}
        </Shelf>
      )}
      <FavoritesShelf libraryId={libraryId} tracks={favTracks.data?.items ?? []} albums={favAlbums.data?.items ?? []} artists={favArtists.data?.items ?? []} />
      {!!top.data?.length && (
        <Shelf title={t("Top Artists")} testId="shelf-top-artists" seeAll={<SeeAll libraryId={libraryId} section="artists" sort="-viewed" />}>
          {top.data.map((it) => <ItemCard key={it.id} it={it} />)}
        </Shelf>
      )}

      <section id="music-library" aria-labelledby="music-library-title" className="scroll-mt-4">
        <h2 id="music-library-title" className="mb-3 text-lg font-semibold">
          {t("Library")}
        </h2>
        <ul className="divide-y divide-border overflow-hidden rounded-lg border border-border bg-surface" data-testid="music-library-list">
          <LibraryRow icon={<Mic2 />} title={t("Artists")} count={artists.data} libraryId={libraryId} section="artists" />
          <LibraryRow icon={<Disc3 />} title={t("Albums")} count={albums.data} libraryId={libraryId} section="albums" />
          <LibraryRow icon={<Music2 />} title={t("Songs")} count={songs.data} libraryId={libraryId} section="songs" />
          <LibraryRow icon={<ListMusic />} title={t("Playlists")} count={playlists.data?.length} libraryId={libraryId} section="playlists" />
          <LibraryRow icon={<Heart />} title={t("Favourites")} count={favTracks.data?.total} libraryId={libraryId} section="favorites" />
          <LibraryRow icon={<Guitar />} title={t("Genres")} libraryId={libraryId} section="genres" />
          {(ready || !!facets.data?.genres.length) && <LibraryRow icon={<Palette />} title={t("Moods & Styles")} libraryId={libraryId} section="moods" />}
          {!!facets.data?.decades.length && <LibraryRow icon={<CalendarDays />} title={t("Decades")} libraryId={libraryId} section="decades" />}
          {(ready || status?.enabled) && <LibraryRow icon={<Sparkles />} title={museOn ? t("Muse & Stations") : t("Stations")} libraryId={libraryId} section="muse" />}
        </ul>
      </section>
    </div>
  );
}

/** Favourite albums, artists and songs (the heart). Albums and artists open; songs play from there. */
function FavoritesShelf({ libraryId, tracks, albums, artists }: { libraryId: number; tracks: ItemSummary[]; albums: ItemSummary[]; artists: ItemSummary[] }) {
  const music = useMusicActions();
  if (!tracks.length && !albums.length && !artists.length) return null;
  return (
    <Shelf title={t("Favourites")} testId="shelf-favorites" seeAll={<SeeAll libraryId={libraryId} section="favorites" />}>
      {[...albums, ...artists].map((it) => (
        <li key={it.id} className="w-36 shrink-0">
          <Link to="/item/$itemId" params={{ itemId: String(it.id) }} className="group block">
            <Poster item={it} shape="square" width={180} className="group-hover:ring-2 group-hover:ring-accent" />
            <div className="mt-2 truncate text-sm font-medium">{it.title}</div>
            <div className="truncate text-xs text-muted">{subtitleFor(it)}</div>
            <RatingStars value={it.userRating} className="mt-0.5" />
          </Link>
        </li>
      ))}
      {tracks.map((track, i) => (
        <li key={track.id} className="w-36 shrink-0">
          <button type="button" onClick={() => music.play(tracks, i, { source: t("Favorites") })} className="group block w-full text-left" aria-label={t("Play {title}", { title: track.title })}>
            <Poster item={track} shape="square" width={180} className="group-hover:ring-2 group-hover:ring-accent" />
            <div className="mt-2 truncate text-sm font-medium">{track.title}</div>
            <div className="truncate text-xs text-muted">{subtitleFor(track)}</div>
            <RatingStars value={track.userRating} className="mt-0.5" />
          </button>
        </li>
      ))}
    </Shelf>
  );
}

export function SectionHeader({ libraryId, name, title, children }: { libraryId: number; name: string; title: string; children?: ReactNode }) {
  return (
    <div className="mb-6">
      <Link to="/library/$libraryId" params={{ libraryId: String(libraryId) }} className="mb-1 inline-flex items-center gap-1 text-sm text-muted hover:text-text">
        <ChevronLeft className="size-4" aria-hidden /> {name}
      </Link>
      <div className="flex flex-wrap items-center gap-3">
        <h1 className="text-2xl font-bold">{title}</h1>
        {children}
      </div>
    </div>
  );
}

const facetRow = "flex items-center gap-4 px-4 py-3 hover:bg-surface-2";

/** Genres, Decades, Moods & Styles, and Muse & Stations: the music pages that aren't item grids. */
export function MusicSectionPage({ libraryId, name, section }: { libraryId: number; name: string; section: "genres" | "decades" | "moods" | "muse" }) {
  const facets = useAlbumFacets(libraryId);
  const { ready } = useMusicStatus();
  const mixes = useMixes(libraryId);
  const museOn = useMuseOn();
  const title = section === "muse" && !museOn ? t("Stations") : t(musicSectionTitles[section]);
  if (facets.isPending && (section === "genres" || section === "decades")) return <Spinner />;
  return (
    <div className="p-6 lg:p-8">
      <SectionHeader libraryId={libraryId} name={name} title={title} />
      {section === "genres" && (
        <FacetList
          empty={t("No genres yet.")}
          rows={[...(facets.data?.genres ?? [])].sort((a, b) => a.value.localeCompare(b.value)).map((g) => ({ key: g.value, label: g.value, count: g.count, search: { genre: g.value } }))}
          libraryId={libraryId}
        />
      )}
      {section === "decades" && (
        <FacetList
          empty={t("No decades yet.")}
          rows={(facets.data?.decades ?? []).map((d) => ({ key: String(d.value), label: t("{decade}s", { decade: String(d.value) }), count: Number(d.count), search: { decade: Number(d.value) } }))}
          libraryId={libraryId}
        />
      )}
      {section === "moods" && <BrowseMoodsAndStyles libraryId={libraryId} genres={facets.data?.genres ?? []} />}
      {section === "muse" && (
        <div className="space-y-8">
          <AnalysisNote />
          {museOn && <MusePanel libraryId={libraryId} />}
          {ready && (
            <div>
              <h2 className="mb-3 text-lg font-semibold">{t("Stations")}</h2>
              <StationChips libraryId={libraryId} />
            </div>
          )}
          {!!mixes.data?.length && (
            <Shelf title={t("Mixes for You")}>
              {mixes.data.map((m) => <MixCard key={m.id} mix={m} />)}
            </Shelf>
          )}
          {!ready && <p className="text-muted">{museOn ? t("Radios and Muse need Soundprint, which hasn't analysed this library yet.") : t("Radios need Soundprint, which hasn't analysed this library yet.")}</p>}
        </div>
      )}
    </div>
  );
}

function FacetList({ rows, libraryId, empty }: { rows: { key: string; label: string; count: number; search: { genre?: string; decade?: number } }[]; libraryId: number; empty: string }) {
  if (!rows.length) return <p className="text-muted">{empty}</p>;
  return (
    <ul className="divide-y divide-border overflow-hidden rounded-lg border border-border bg-surface">
      {rows.map((r) => (
        <li key={r.key}>
          <Link to="/library/$libraryId/$section" params={{ libraryId: String(libraryId), section: "albums" }} search={r.search} className={clsx(facetRow)}>
            <span className="flex-1 font-medium">{r.label}</span>
            <span className="text-sm text-muted tabular-nums">{tn("{count} album", "{count} albums", r.count)}</span>
            <ChevronRight className="size-4 text-faint" aria-hidden />
          </Link>
        </li>
      ))}
    </ul>
  );
}

