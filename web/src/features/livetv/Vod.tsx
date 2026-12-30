import { useInfiniteQuery, useQuery, useQueryClient } from "@tanstack/react-query";
import { Link, useNavigate } from "@tanstack/react-router";
import { Bookmark, BookmarkCheck, Captions, Check, ChevronLeft, ChevronRight, EyeOff, Filter, MoreHorizontal, Play, RotateCcw, Search, X } from "lucide-react";
import { clsx } from "clsx";
import { type ReactNode, useEffect, useRef, useState } from "react";
import { api, unwrap, vodImageUrl } from "@/api/client";
import { meQuery } from "@/api/queries";
import type { ContinueEntry } from "@/api/types";
import { Menu, MenuItem } from "@/components/Menu";
import { toast } from "@/components/Toast";
import { useRemoveVodFromContinue } from "@/features/home/ContinueWatching";
import { Alert, Button, Input, Select, Spinner } from "@/components/ui";
import { formatDuration, formatTrackTime } from "@/features/browse/format";
import { Poster } from "@/features/browse/Poster";
import { Rating } from "@/features/music/Rating";
import { cueCss, resolveSubtitleStyle } from "@/lib/subtitleStyle";
import { deviceProfile } from "@/features/player/deviceProfile";
import { MenuHeading, MenuItem as PlayerMenuItem } from "@/features/player/PlayerMenu";
import { trackLabel } from "@/features/player/trackLabel";
import { useVideoTurn } from "@/features/player/useVideoTurn";
import { t, tk, tn, tr } from "@/i18n";
import {
  type VodFilters,
  type VodMovie,
  type VodSeries,
  type VodSort,
  saveActive,
  useVodWatched,
  useVodWatchlist,
  vodCategoriesQuery,
  vodContinueQuery,
  vodGenresQuery,
  vodMovieQuery,
  vodMoviesQuery,
  vodSeriesCategoriesQuery,
  vodSeriesContinueQuery,
  vodSeriesGenresQuery,
  vodSeriesListQuery,
  vodFollowsQuery,
  vodStatusQuery,
} from "./vodApi";
import { SaveMovieButton, SavesLink } from "./VodSaves";
import { RecommendedRow } from "./VodSuggestions";
import { type VodPick, type VodSession, renditionIndex, subtitleLabel, subtitleNeedsSession, textSubtitles } from "./vodTracks";

// Movies and shows on demand (LIVE-6): two pages, VOD Movies (/vod) and VOD Shows
// (/vod/shows), each browsed by category, search, sort and filters; a film's page; and the
// player both use.

export function stored(k: string) {
  try {
    return localStorage.getItem(k);
  } catch {
    return null;
  }
}
export function store(k: string, v: string) {
  try {
    localStorage.setItem(k, v);
  } catch {
    /* private mode */
  }
}

/** A VOD film shaped for the library's Poster (artwork by URL, resume bar, watched tick). */
function posterItem(m: VodMovie) {
  return {
    title: m.title,
    type: "movie" as const,
    available: true,
    images: {},
    viewOffsetMs: m.positionMs,
    durationMs: m.runtimeMs,
    viewCount: m.watched ? 1 : 0,
  };
}

/** A show shaped for the library's Poster (watched tick once every episode is watched). */
export function showPosterItem(m: VodSeries) {
  return {
    title: m.title,
    type: "show" as const,
    available: true,
    images: {},
    viewCount: m.watched ? 1 : 0,
    leafCount: m.episodeCount || undefined,
    watchedLeafCount: m.episodeCount ? m.watchedCount : undefined,
  };
}

/** A tile's poster: a green ring when the library already has the title (with a tooltip
 * and a label for screen readers), else the accent ring on hover. */
function TilePoster({ item, src, inLibrary }: { item: Parameters<typeof Poster>[0]["item"]; src?: string; inLibrary?: boolean }) {
  return (
    <div title={inLibrary ? t("In your library") : undefined}>
      <Poster
        item={item}
        src={src}
        className={clsx("transition-transform group-hover:scale-[1.03]", inLibrary ? "ring-2 ring-success" : "group-hover:ring-2 group-hover:ring-accent")}
      />
      {inLibrary && <span className="sr-only">{t("In your library")}</span>}
    </div>
  );
}

function VodTile({ movie: m }: { movie: VodMovie }) {
  return (
    <Link to="/vod/$movieId" params={{ movieId: String(m.id) }} className="group block">
      <TilePoster item={posterItem(m)} src={m.posterUrl} inLibrary={m.inLibrary} />
      <div className="mt-2 truncate text-sm font-medium" title={m.title}>
        {m.title}
      </div>
      <div className="truncate text-xs text-muted">
        {[m.year, formatDuration(m.runtimeMs)].filter(Boolean).join(" · ")}
      </div>
    </Link>
  );
}

function ShowTile({ show: m }: { show: VodSeries }) {
  const next = m.nextEpisode;
  const sub = next
    ? `${t("S{season} · E{episode}", { season: next.season, episode: next.episode })}${next.positionMs ? ` · ${t("resume")}` : ""}`
    : [m.year, m.seasonCount ? tn("{count} season", "{count} seasons", m.seasonCount) : ""]
        .filter(Boolean)
        .join(" · ");
  return (
    <Link to="/vod/shows/$seriesId" params={{ seriesId: String(m.id) }} className="group block">
      <TilePoster item={showPosterItem(m)} src={m.posterUrl} inLibrary={m.inLibrary} />
      <div className="mt-2 truncate text-sm font-medium" title={m.title}>
        {m.title}
      </div>
      <div className="truncate text-xs text-muted">{sub}</div>
    </Link>
  );
}

/** The VOD Movies page (LIVE-6). */
export function VodPage() {
  return (
    <div className="space-y-4 p-4 lg:p-6">
      <div className="flex items-center gap-4">
        <h1 className="text-2xl font-bold">{t("VOD Movies")}</h1>
        <SavesLink />
      </div>
      <VodBrowse kind="movies" />
    </div>
  );
}

/** The VOD Shows page: series from Xtream Codes sources. */
export function VodShowsPage() {
  return (
    <div className="space-y-4 p-4 lg:p-6">
      <div className="flex items-center gap-4">
        <h1 className="text-2xl font-bold">{t("VOD Shows")}</h1>
        <SavesLink />
      </div>
      <VodBrowse kind="shows" />
    </div>
  );
}

function Chip({ label, onClear }: { label: string; onClear: () => void }) {
  return (
    <span className="flex items-center gap-1 rounded-full bg-accent/15 py-0.5 pr-1 pl-3 text-xs text-accent">
      {label}
      <button onClick={onClear} className="rounded-full p-0.5 hover:bg-accent/20" aria-label={t("Remove filter {label}", { label })}>
        <X className="size-3" />
      </button>
    </span>
  );
}

const DECADES = [2020, 2010, 2000, 1990, 1980, 1970, 1960, 1950, 1940, 1930];
const WATCHED_LABELS: Record<NonNullable<VodFilters["watched"]>, string> = {
  unwatched: tk("Unwatched"),
  inProgress: tk("In progress"),
  watched: tk("Watched"),
};

function readFilters(key: string): VodFilters {
  try {
    const v = JSON.parse(stored(key) ?? "{}") as VodFilters;
    return v && typeof v === "object" ? v : {};
  } catch {
    return {};
  }
}

/** A tile in a VOD page's Continue Watching row, with a "…" menu (hover, or right-click) to
 * remove it, as on Home. For a show, removing hides the show until it's watched again. */
function ResumeTile({ title, entry, children }: { title: string; entry?: ContinueEntry; children: ReactNode }) {
  const remove = useRemoveVodFromContinue();
  const [open, setOpen] = useState(false);
  return (
    <li
      className="group/tile relative w-36 shrink-0"
      onContextMenu={(ev) => {
        if (!entry) return;
        ev.preventDefault();
        setOpen(true);
      }}
    >
      {children}
      {entry && (
        <div
          className={clsx(
            "absolute top-1.5 right-1.5 z-20 rounded-full bg-black/70 text-white transition-opacity [&>div>button]:text-white",
            open ? "opacity-100" : "opacity-0 group-hover/tile:opacity-100 focus-within:opacity-100",
          )}
        >
          <Menu label={t("More actions for {title}", { title })} trigger={<MoreHorizontal className="size-4" />} open={open} onOpenChange={setOpen} floating>
            <MenuItem icon={<EyeOff />} onClick={() => remove.mutate(entry)}>
              {t("Remove from Continue Watching")}
            </MenuItem>
          </Menu>
        </div>
      )}
    </li>
  );
}

/** Browsing films or shows: categories, search, sort, filters, Continue Watching and a poster grid. */
export function VodBrowse({ kind }: { kind: "movies" | "shows" }) {
  const shows = kind === "shows";
  // Remembered per page (the shows' keys are their own).
  const k = (name: string) => (shows ? `marquee.vod.shows.${name}` : `marquee.vod.${name}`);
  const [chosenCategory, setCategory] = useState(() => stored(k("category")) ?? "");
  const [sort, setSort] = useState<VodSort>(() => (stored(k("sort")) as VodSort | null) ?? "title");
  const [filters, setFilters] = useState<VodFilters>(() => readFilters(k("filters")));
  const [filtersOpen, setFiltersOpen] = useState(false);
  const [text, setText] = useState("");
  const [q, setQ] = useState("");
  useEffect(() => store(k("category"), chosenCategory), [chosenCategory]); // eslint-disable-line react-hooks/exhaustive-deps
  useEffect(() => store(k("sort"), sort), [sort]); // eslint-disable-line react-hooks/exhaustive-deps
  useEffect(() => store(k("filters"), JSON.stringify(filters)), [filters]); // eslint-disable-line react-hooks/exhaustive-deps
  useEffect(() => {
    const t = setTimeout(() => setQ(text.trim()), 250);
    return () => clearTimeout(t);
  }, [text]);
  const set = (patch: Partial<VodFilters>) => setFilters((f) => ({ ...f, ...patch }));

  const categories = useQuery(shows ? vodSeriesCategoriesQuery : vodCategoriesQuery);
  // A remembered category that no longer exists would leave an empty grid under a select
  // showing "All": it means all.
  const category =
    chosenCategory && categories.data && !categories.data.some((c) => c.name === chosenCategory) ? "" : chosenCategory;
  const genres = useQuery(shows ? vodSeriesGenresQuery : vodGenresQuery);
  const status = useQuery(vodStatusQuery);
  const sources = (status.data?.sources ?? []).filter((s) => (shows ? s.series > 0 : s.movies > 0));
  const movieResume = useQuery({ ...vodContinueQuery, enabled: !shows });
  const showResume = useQuery({ ...vodSeriesContinueQuery, enabled: shows });
  const movies = useInfiniteQuery({ ...vodMoviesQuery(category, q, sort, filters), enabled: !shows });
  const series = useInfiniteQuery({ ...vodSeriesListQuery(category, q, sort, filters), enabled: shows });
  const list = shows ? series : movies;
  const items: (VodMovie | VodSeries)[] = shows
    ? (series.data?.pages.flatMap((p) => p.series) ?? [])
    : (movies.data?.pages.flatMap((p) => p.movies) ?? []);
  const total = shows ? series.data?.pages[0]?.total : movies.data?.pages[0]?.total;
  const all = categories.data?.reduce((n, c) => n + c.count, 0);
  const filtered = !!(filters.genre || filters.decade || filters.minRating || filters.watched || filters.sourceId || filters.inLibrary);
  const sourceName = sources.find((s) => s.id === filters.sourceId)?.name ?? filters.sourceId;

  // Load the next page as the end of the grid comes into view.
  const sentinel = useRef<HTMLDivElement>(null);
  const { hasNextPage, isFetchingNextPage, fetchNextPage } = list;
  useEffect(() => {
    const el = sentinel.current;
    if (!el || !hasNextPage) return;
    const io = new IntersectionObserver(
      ([e]) => e?.isIntersecting && !isFetchingNextPage && void fetchNextPage(),
      { rootMargin: "800px" },
    );
    io.observe(el);
    return () => io.disconnect();
  }, [hasNextPage, isFetchingNextPage, fetchNextPage]);

  const resumeMovies = movieResume.data ?? [];
  const resumeShows = showResume.data ?? [];
  const showResumeRow = !category && !q && !filtered && (shows ? resumeShows.length : resumeMovies.length) > 0;

  return (
    <div className="space-y-6">
      <div className="space-y-3">
        <div className="flex flex-wrap items-center gap-3">
          <div className="w-full sm:w-56">
            <Select value={category} onChange={(e) => setCategory(e.target.value)} aria-label={t("Category")}>
              <option value="">
                {shows ? t("All shows") : t("All movies")}
                {all != null ? ` (${all})` : ""}
              </option>
              {categories.data?.map((c) => (
                <option key={c.name} value={c.name}>
                  {c.name} ({c.count})
                </option>
              ))}
            </Select>
          </div>
          <div className="relative w-full sm:w-64">
            <Search className="pointer-events-none absolute top-1/2 left-3 size-4 -translate-y-1/2 text-faint" aria-hidden />
            <Input
              value={text}
              onChange={(e) => setText(e.target.value)}
              placeholder={shows ? t("Search shows") : t("Search movies")}
              aria-label={shows ? t("Search shows") : t("Search movies")}
              className="pl-9"
            />
          </div>
          <div className="flex w-full items-center gap-2 sm:ml-auto sm:w-auto">
            <Button
              size="sm"
              variant={filtersOpen || filtered ? "primary" : "secondary"}
              onClick={() => setFiltersOpen((v) => !v)}
              aria-expanded={filtersOpen}
            >
              <Filter className="size-4" /> {t("Filter")}
            </Button>
            <div className="w-full sm:w-44">
              <Select value={sort} onChange={(e) => setSort(e.target.value as VodSort)} aria-label={t("Sort")}>
                <option value="title">{t("Title")}</option>
                <option value="added">{t("Recently added")}</option>
                <option value="year">{t("Release year")}</option>
                <option value="rating">{t("Rating")}</option>
              </Select>
            </div>
          </div>
        </div>
        {filtersOpen && (
          <div className="rounded-lg border border-border bg-surface p-4">
            <div className={clsx("grid gap-3 sm:grid-cols-2", sources.length > 1 ? "lg:grid-cols-6" : "lg:grid-cols-5")}>
              <Select
                aria-label={t("Watched state")}
                value={filters.watched ?? ""}
                onChange={(e) => set({ watched: (e.target.value || undefined) as VodFilters["watched"] })}
              >
                <option value="">{t("Watched or not")}</option>
                <option value="unwatched">{shows ? t("Unwatched episodes") : t("Unwatched")}</option>
                <option value="inProgress">{t("In progress")}</option>
                <option value="watched">{t("Watched")}</option>
              </Select>
              <Select aria-label={t("Genre")} value={filters.genre ?? ""} onChange={(e) => set({ genre: e.target.value || undefined })}>
                <option value="">{t("All genres")}</option>
                {genres.data?.map((g) => (
                  <option key={g.name} value={g.name}>
                    {g.name} ({g.count})
                  </option>
                ))}
              </Select>
              <Select
                aria-label={t("Decade")}
                value={filters.decade ?? ""}
                onChange={(e) => set({ decade: e.target.value ? Number(e.target.value) : undefined })}
              >
                <option value="">{t("Any decade")}</option>
                {DECADES.map((d) => (
                  <option key={d} value={d}>
                    {t("{decade}s", { decade: String(d) })}
                  </option>
                ))}
              </Select>
              <Select
                aria-label={t("Minimum rating")}
                value={filters.minRating ?? ""}
                onChange={(e) => set({ minRating: e.target.value ? Number(e.target.value) : undefined })}
              >
                <option value="">{t("Any rating")}</option>
                {[9, 8, 7, 6, 5].map((r) => (
                  <option key={r} value={r}>
                    {t("Rated {rating}+", { rating: r })}
                  </option>
                ))}
              </Select>
              <Select
                aria-label={t("In my library")}
                value={filters.inLibrary ?? ""}
                onChange={(e) => set({ inLibrary: (e.target.value || undefined) as VodFilters["inLibrary"] })}
              >
                <option value="">{t("In my library: any")}</option>
                <option value="yes">{t("In my library: yes")}</option>
                <option value="no">{t("In my library: no")}</option>
              </Select>
              {sources.length > 1 && (
                <Select aria-label={t("Source")} value={filters.sourceId ?? ""} onChange={(e) => set({ sourceId: e.target.value || undefined })}>
                  <option value="">{t("All sources")}</option>
                  {sources.map((s) => (
                    <option key={s.id} value={s.id}>
                      {s.name}
                    </option>
                  ))}
                </Select>
              )}
            </div>
          </div>
        )}
        {filtered && (
          <div className="flex flex-wrap items-center gap-2">
            {filters.watched && (
              <Chip label={t(WATCHED_LABELS[filters.watched])} onClear={() => set({ watched: undefined })} />
            )}
            {filters.genre && <Chip label={filters.genre} onClear={() => set({ genre: undefined })} />}
            {filters.decade && <Chip label={t("{decade}s", { decade: String(filters.decade) })} onClear={() => set({ decade: undefined })} />}
            {filters.minRating && <Chip label={t("Rated {rating}+", { rating: filters.minRating })} onClear={() => set({ minRating: undefined })} />}
            {filters.sourceId && <Chip label={sourceName ?? t("Source")} onClear={() => set({ sourceId: undefined })} />}
            {filters.inLibrary && (
              <Chip label={filters.inLibrary === "yes" ? t("In my library") : t("Not in my library")} onClear={() => set({ inLibrary: undefined })} />
            )}
            <button onClick={() => setFilters({})} className="text-xs text-muted hover:text-text">
              {t("Clear all")}
            </button>
          </div>
        )}
      </div>

      {!category && !q && !filtered && <RecommendedRow kind={shows ? "series" : "movie"} />}

      {shows && !category && !q && !filtered && <FollowingRow />}

      {showResumeRow && (
        <section>
          <h2 className="mb-3 text-lg font-semibold">{t("Continue Watching")}</h2>
          <ul className="flex gap-4 overflow-x-auto overflow-y-hidden overscroll-x-contain pb-2">
            {shows
              ? resumeShows.map((m) => (
                  <ResumeTile key={m.id} title={m.title} entry={m.nextEpisode ? ({ key: `vodEpisode:${m.nextEpisode.id}`, vodEpisode: m.nextEpisode } as ContinueEntry) : undefined}>
                    <ShowTile show={m} />
                  </ResumeTile>
                ))
              : resumeMovies.map((m) => (
                  <ResumeTile key={m.id} title={m.title} entry={{ key: `vodMovie:${m.id}`, vodMovie: m } as ContinueEntry}>
                    <VodTile movie={m} />
                  </ResumeTile>
                ))}
          </ul>
        </section>
      )}

      <section>
        {(category || q || filtered) && total != null && (
          <p className="mb-3 text-sm text-muted">
            {shows ? tn("{count} show", "{count} shows", total) : tn("{count} movie", "{count} movies", total)}
          </p>
        )}
        {list.isPending ? (
          <Spinner />
        ) : list.isError ? (
          <Alert tone="error">{list.error.message}</Alert>
        ) : !items.length ? (
          <p className="text-muted">
            {q
              ? shows
                ? t("No shows match “{query}”.", { query: q })
                : t("No movies match “{query}”.", { query: q })
              : filtered
                ? t("Nothing matches these filters.")
                : shows
                  ? t("No shows here yet.")
                  : t("No movies here yet.")}
          </p>
        ) : (
          <ul className="grid grid-cols-[repeat(auto-fill,minmax(150px,1fr))] gap-4">
            {items.map((m) => (
              <li key={m.id}>{shows ? <ShowTile show={m as VodSeries} /> : <VodTile movie={m as VodMovie} />}</li>
            ))}
          </ul>
        )}
        <div ref={sentinel} />
        {isFetchingNextPage && <Spinner />}
      </section>
    </div>
  );
}

/** VOD Shows: the shows the person follows (new episodes saved automatically), with what
 * each saved and why it stopped, if it has. */
function FollowingRow() {
  const follows = useQuery(vodFollowsQuery());
  const list = follows.data ?? [];
  if (list.length === 0) return null;
  return (
    <section data-testid="vod-following">
      <h2 className="mb-3 text-lg font-semibold">{t("Following")}</h2>
      <ul className="flex gap-4 overflow-x-auto overflow-y-hidden overscroll-x-contain pb-2">
        {list.map((f) => (
          <li key={f.seriesId} className="w-36 shrink-0">
            <Link to="/vod/shows/$seriesId" params={{ seriesId: String(f.seriesId) }} className="group block">
              <TilePoster item={{ title: f.title, type: "show" as const, available: true, images: {} }} src={f.posterUrl} />
              <div className="mt-2 truncate text-sm font-medium" title={f.title}>
                {f.title}
              </div>
              <div className={clsx("truncate text-xs", f.status === "following" ? "text-muted" : "text-warning")} title={f.statusText}>
                {f.statusText ||
                  `${tn("{count} saved", "{count} saved", f.episodesSaved)}${f.episodesQueued ? ` · ${tn("{count} saving", "{count} saving", f.episodesQueued)}` : ""}`}
              </div>
            </Link>
          </li>
        ))}
      </ul>
    </section>
  );
}

/** A film's page: backdrop, poster, details from TMDB (or the source), and Play. */
export function VodMoviePage({ movieId }: { movieId: number }) {
  // While it's being saved, the button's state follows along.
  const movie = useQuery({
    ...vodMovieQuery(movieId),
    // Also while the copy's quality is being checked, to compare it with the library's.
    refetchInterval: (q) =>
      saveActive(q.state.data?.save?.state) ? 2000 : q.state.data?.library?.pending ? 4000 : false,
  });
  const watched = useVodWatched(movieId);
  const watchlist = useVodWatchlist();
  const navigate = useNavigate();
  const qc = useQueryClient();
  if (movie.isPending) return <Spinner />;
  if (movie.isError)
    return (
      <div className="p-8">
        <Alert tone="error">{movie.error.message}</Alert>
      </div>
    );
  const m = movie.data;
  const play = (t?: number) =>
    navigate({ to: "/vod/$movieId/play", params: { movieId: String(m.id) }, search: { t } });
  const resume = (m.positionMs ?? 0) > 0;
  const isWatched = watched.isPending ? !!watched.variables : m.watched;
  // Optimistic while the request is in flight; otherwise whatever the server says.
  const listed = watchlist.isPending ? !!watchlist.variables?.on : !!m.watchlisted;
  const meta = [m.year ? String(m.year) : "", m.contentRating ?? "", formatDuration(m.runtimeMs)].filter(Boolean);

  return (
    <div className="relative">
      {m.backdropUrl && (
        <div className="pointer-events-none absolute inset-x-0 top-0 h-[28rem] overflow-hidden" aria-hidden>
          <img src={vodImageUrl(m.backdropUrl, 960)} alt="" className="size-full object-cover object-top opacity-35" />
          <div className="absolute inset-0 bg-gradient-to-t from-bg via-bg/60 to-transparent" />
          <div className="absolute inset-0 bg-gradient-to-r from-bg/80 to-transparent" />
        </div>
      )}
      <div className="relative p-6 lg:p-8">
        <div className="flex flex-col gap-8 sm:flex-row">
          <div className="w-44 shrink-0 sm:w-56">
            <Poster item={posterItem(m)} src={m.posterUrl} />
          </div>
          <div className="min-w-0 flex-1">
            <nav aria-label={t("Breadcrumb")} className="mb-2 flex items-center gap-1 text-sm text-muted">
              <Link to="/vod" className="hover:text-text">
                {t("VOD Movies")}
              </Link>
              {m.category && (
                <>
                  <ChevronRight className="size-4" aria-hidden />
                  <span>{m.category}</span>
                </>
              )}
            </nav>
            <h1 className="text-3xl font-bold">{m.title}</h1>
            {meta.length > 0 && <div className="mt-2 text-sm text-muted">{meta.join(" · ")}</div>}
            {m.genres.length > 0 && <div className="mt-1 text-sm text-faint">{m.genres.join(", ")}</div>}
            {m.rating != null && (
              <div className="mt-3 flex flex-wrap gap-2">
                <span title={t("TMDB user score")} className="inline-flex items-center gap-1.5 rounded-md bg-surface-2/80 px-2 py-1 text-sm">
                  <span className="text-xs font-semibold text-muted">TMDB</span>
                  <span className="font-semibold">{m.rating.toFixed(1)}</span>
                </span>
              </div>
            )}
            <div className="mt-5 flex flex-wrap items-center gap-3">
              {/* The library's copy comes first; the stream on demand stays a click away. */}
              {m.libraryItemId ? (
                <>
                  <Button
                    variant="primary"
                    onClick={() => navigate({ to: "/play/$itemId", params: { itemId: String(m.libraryItemId) }, search: { vm: m.id } })}
                  >
                    <Play className="size-4 fill-current" /> {t("Play from library")}
                  </Button>
                  <Button onClick={() => play()}>
                    <Play className="size-4" /> {resume ? t("Resume on VOD from {time}", { time: formatTrackTime(m.positionMs) }) : t("Play on VOD")}
                  </Button>
                </>
              ) : (
                <>
                  <Button variant="primary" onClick={() => play()}>
                    <Play className="size-4 fill-current" /> {resume ? t("Resume from {time}", { time: formatTrackTime(m.positionMs) }) : t("Play")}
                  </Button>
                  {resume && (
                    <Button onClick={() => play(0)}>
                      <RotateCcw className="size-4" /> {t("Play from start")}
                    </Button>
                  )}
                </>
              )}
              <Button
                variant="ghost"
                onClick={() => watched.mutate(!isWatched)}
                aria-pressed={isWatched}
                title={isWatched ? t("Mark as unwatched") : t("Mark as watched")}
              >
                <Check className={isWatched ? "size-4 text-success" : "size-4"} /> {isWatched ? t("Watched") : t("Mark watched")}
              </Button>
              <Button
                variant="ghost"
                onClick={() => watchlist.mutate({ kind: "movie", id: m.id, on: !listed }, { onError: (e) => toast(e.message, { tone: "error" }) })}
                aria-pressed={listed}
              >
                {listed ? <BookmarkCheck className="size-4 text-accent" /> : <Bookmark className="size-4" />} {listed ? t("On watchlist") : t("Watchlist")}
              </Button>
              {m.canSave && <SaveMovieButton movieId={m.id} save={m.save} library={m.library} targets={m} />}
            </div>
            <div className="mt-3 flex items-center gap-2 text-sm text-muted">
              <span>{t("Your rating")}</span>
              <Rating
                key={m.id}
                value={m.userRating}
                testId="vod-rating"
                save={(rating) =>
                  unwrap(api.PUT("/livetv/vod/movies/{movieId}/rating", { params: { path: { movieId: m.id } }, body: { rating } }))
                }
                onChange={() => void qc.invalidateQueries({ queryKey: ["vod"] })}
              />
            </div>
            {m.libraryItemId && (
              <p className="mt-3 text-sm text-muted">
                {tr("In your library · <a>Open its page</a>", {
                  a: (s) => (
                    <Link to="/item/$itemId" params={{ itemId: String(m.libraryItemId) }} className="text-accent hover:underline">
                      {s}
                    </Link>
                  ),
                })}
              </p>
            )}
            {m.tagline && <p className="mt-4 text-lg text-muted italic">{m.tagline}</p>}
            {m.overview && <p className="mt-5 max-w-3xl leading-relaxed text-text/90">{m.overview}</p>}
            {!m.matched && <p className="mt-4 text-sm text-faint">{t("Details from the source (not matched to TMDB).")}</p>}
          </div>
        </div>
        {(m.director || m.cast.length > 0) && (
          <section className="mt-10">
            {m.director && (
              <div className="mb-4 text-sm">
                <span className="text-muted">{t("Directed by")} </span>
                <span className="font-medium">{m.director}</span>
              </div>
            )}
            {m.cast.length > 0 && (
              <>
                <h2 className="mb-3 text-lg font-semibold">{t("Cast")}</h2>
                <ul className="grid grid-cols-2 gap-x-8 gap-y-2 text-sm sm:grid-cols-3 lg:grid-cols-4">
                  {m.cast.map((c) => (
                    <li key={c.name + (c.character ?? "")} className="min-w-0">
                      <div className="truncate font-medium">{c.name}</div>
                      {c.character && <div className="truncate text-muted">{c.character}</div>}
                    </li>
                  ))}
                </ul>
              </>
            )}
          </section>
        )}
      </div>
    </div>
  );
}

/** What VodVideo shows over the picture: the current time and length, for Up Next. */
export type VodOverlay = (time: number, duration: number) => ReactNode;

/** Safari makes its own choice of subtitles within this long of a video starting. */
const SETTLE_MS = 2000;

/** A track in the player's menu. */
type TrackOption = { id: number; label: string };
type TrackMenu = { audio: TrackOption[]; audioOn: number; subtitles: TrackOption[]; subtitleOn: number };

/**
 * Full-screen playback through the server (the source's own HLS, or a file made into HLS),
 * seekable, reporting progress against the session. Films and episodes both use it.
 */
export function VodVideo({
  sessionKey,
  start,
  startMs,
  title,
  subtitle,
  onBack,
  backLabel,
  onEnded,
  overlay,
}: {
  /** The film or episode; render with it as the key, so another one starts afresh. */
  sessionKey: string;
  /** Starts a session; a track chosen in the player starts another, from where it was. */
  start: (pick: VodPick) => Promise<VodSession>;
  startMs?: number;
  title?: string;
  subtitle?: string;
  onBack: () => void;
  backLabel: string;
  /** Called after the last position is reported; defaults to onBack. */
  onEnded?: () => void;
  overlay?: VodOverlay;
}) {
  const video = useRef<HTMLVideoElement>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [time, setTime] = useState(0);
  const [duration, setDuration] = useState(0);
  const qc = useQueryClient();
  const me = useQuery(meQuery);
  const [pick, setPick] = useState<VodPick>({});
  const [tracks, setTracks] = useState<TrackMenu | null>(null);
  const [menu, setMenu] = useState(false);
  // How the stream now playing changes tracks; set by the effect that starts it.
  const control = useRef<{ audio: (id: number) => void; subtitle: (id: number) => void } | null>(null);
  // The session before this one, until it has ended: a source may allow one connection only.
  const closing = useRef<Promise<unknown>>(Promise.resolve());
  const ended = useRef(onEnded ?? onBack);
  useEffect(() => {
    ended.current = onEnded ?? onBack;
  });

  const turn = useVideoTurn(video); // music stops as this opens

  useEffect(() => {
    let hls: { destroy: () => void } | null = null;
    let session: string | null = null;
    let cancelled = false;
    let timer: ReturnType<typeof setInterval> | undefined;
    const v = video.current;
    const report = () => {
      if (!session || !v || v.currentTime <= 0) return Promise.resolve();
      return api
        .PATCH("/livetv/vod/sessions/{sessionId}", {
          params: { path: { sessionId: session } },
          body: {
            positionMs: Math.round(v.currentTime * 1000),
            durationMs: Number.isFinite(v.duration) ? Math.round(v.duration * 1000) : undefined,
          },
        })
        .catch(() => {});
    };
    const stop = (id: string) =>
      api.DELETE("/livetv/vod/sessions/{sessionId}", { params: { path: { sessionId: id } } }).catch(() => {});
    const onPause = () => void report();
    let finished = false;
    const onEnd = () => {
      if (finished) return;
      finished = true;
      void report().then(() => ended.current());
    };
    // A file a little shorter than its stated length ends early on the server, and hls.js then
    // waits at the end for data that never comes: near the end, a stall that lasts is the end.
    let stall: ReturnType<typeof setTimeout> | undefined;
    const onWaiting = () => {
      if (!v) return;
      clearTimeout(stall);
      const at = v.currentTime;
      stall = setTimeout(() => {
        const left = v.duration - v.currentTime;
        if (!v.paused && Number.isFinite(left) && left < 60 && v.currentTime - at < 0.5) onEnd();
      }, 5000);
    };
    const onTime = () => {
      if (!v) return;
      setTime(v.currentTime);
      if (Number.isFinite(v.duration)) setDuration(v.duration);
    };
    v?.addEventListener("pause", onPause);
    v?.addEventListener("ended", onEnd);
    v?.addEventListener("waiting", onWaiting);
    v?.addEventListener("timeupdate", onTime);
    (async () => {
      // The player code loads while the session starts; if it fails to load, the session is ended.
      const hlsModule = import("hls.js");
      hlsModule.catch(() => {});
      await closing.current;
      if (cancelled) return;
      const s = await start(pick);
      let Hls: typeof import("hls.js").default;
      try {
        Hls = (await hlsModule).default;
      } catch (e) {
        void stop(s.id);
        throw e;
      }
      if (cancelled) return void stop(s.id);
      session = s.id;
      if (!v) return;
      const at = (pick.startMs ?? startMs ?? s.startMs ?? 0) / 1000;
      const subs = s.subtitleTracks ?? [];
      let subtitleOn = s.subtitleIndex ?? -1;
      let settledAt = Infinity;
      v.addEventListener("playing", () => (settledAt = performance.now() + SETTLE_MS), { once: true });
      /** Subtitles the viewer switched to, here or in the browser's own menu: shown as on, and remembered. */
      const switched = (index: number) => {
        if (cancelled || index === subtitleOn) return;
        subtitleOn = index;
        setTracks((m) => m && { ...m, subtitleOn: index });
        void api
          .PATCH("/livetv/vod/sessions/{sessionId}", {
            params: { path: { sessionId: s.id } },
            body: { positionMs: Math.round(v.currentTime * 1000), subtitleIndex: index },
          })
          .catch(() => {});
      };
      const again = (p: VodPick) => {
        v.defaultPlaybackRate = v.playbackRate; // loading another stream would reset the speed
        setLoading(true);
        setError(null);
        // Before it has got to where it starts, the position isn't the viewer's yet.
        setPick({ ...p, startMs: Math.round((v.currentTime || at) * 1000) });
      };
      /** Shows a text subtitle of the stream (−1 = none). */
      let show: (index: number) => void = () => {};
      if (s.audioTracks) {
        setTracks({
          audio: s.audioTracks.map((x) => ({ id: x.index, label: trackLabel(x) })),
          audioOn: s.audioIndex ?? -1,
          subtitles: subs.map((x) => ({ id: x.index, label: subtitleLabel(x) })),
          subtitleOn,
        });
        control.current = {
          audio: (audioIndex) => again({ audioIndex }),
          subtitle: (index) => {
            if (subtitleNeedsSession(subs, subtitleOn, index)) return again({ subtitleIndex: index });
            switched(index); // first: a change to anything else isn't the viewer's
            show(index);
          },
        };
      }
      if (Hls.isSupported()) {
        const h = new Hls({ startPosition: at, maxBufferLength: 30, backBufferLength: 60 });
        hls = h;
        h.loadSource(s.url);
        h.attachMedia(v);
        h.on(Hls.Events.MANIFEST_PARSED, () => void turn.start(v).catch(() => {}));
        if (s.audioTracks) {
          const at = (index: number) => h.subtitleTracks.findIndex((r) => renditionIndex(r.url) === index);
          show = (index) => {
            h.subtitleTrack = at(index);
          };
          let listed = false;
          h.on(Hls.Events.SUBTITLE_TRACKS_UPDATED, () => {
            if (listed || h.subtitleTracks.length === 0) return;
            listed = true;
            show(subtitleOn);
          });
          h.on(Hls.Events.SUBTITLE_TRACK_SWITCH, (_, d) => {
            if (!listed) return;
            const r = h.subtitleTracks[d.id];
            const index = r ? renditionIndex(r.url) : -1;
            // With an image subtitle in the picture, no text subtitle is on.
            if (index === subtitleOn || (index < 0 && subs.some((x) => x.image && x.index === subtitleOn))) return;
            // Safari turns one on by itself while a video starts; later, it's the viewer's
            // choice in the browser's own menu.
            if (performance.now() < settledAt) setTimeout(() => !cancelled && show(subtitleOn));
            else switched(index);
          });
        } else {
          // Passed through from the source: the tracks its stream lists.
          const list = () =>
            setTracks({
              audio: h.audioTracks.map((a, id) => ({ id, label: a.name })),
              audioOn: h.audioTrack,
              subtitles: h.subtitleTracks.map((a, id) => ({ id, label: a.name })),
              subtitleOn: h.subtitleTrack,
            });
          for (const e of [
            Hls.Events.AUDIO_TRACKS_UPDATED,
            Hls.Events.AUDIO_TRACK_SWITCHED,
            Hls.Events.SUBTITLE_TRACKS_UPDATED,
            Hls.Events.SUBTITLE_TRACK_SWITCH,
          ] as const)
            h.on(e, list);
          control.current = {
            audio: (id) => {
              h.audioTrack = id;
            },
            subtitle: (id) => {
              h.subtitleTrack = id;
            },
          };
        }
        let recovered = false;
        h.on(Hls.Events.ERROR, (_, d) => {
          if (!d.fatal) return;
          if (!recovered && d.type === Hls.ErrorTypes.NETWORK_ERROR) {
            recovered = true;
            h.startLoad();
          } else if (!recovered && d.type === Hls.ErrorTypes.MEDIA_ERROR) {
            recovered = true;
            h.recoverMediaError();
          } else setError(t("Playback stopped."));
        });
      } else {
        v.src = s.url; // Safari plays HLS itself
        const text = textSubtitles(subs);
        show = (index) =>
          Array.from(v.textTracks)
            .filter((x) => x.kind === "subtitles" || x.kind === "captions" || (x.kind as string) === "forced")
            .forEach((x, i) => {
              x.mode = text[i]?.index === index ? "showing" : "disabled";
            });
        v.addEventListener(
          "loadedmetadata",
          () => {
            if (at) v.currentTime = at;
            if (s.audioTracks) show(subtitleOn);
            void turn.start(v).catch(() => {});
          },
          { once: true },
        );
      }
      timer = setInterval(() => !v.paused && void report(), 10_000);
    })()
      .catch((e: Error) => !cancelled && setError(e.message))
      .finally(() => !cancelled && setLoading(false));
    return () => {
      cancelled = true;
      control.current = null;
      clearInterval(timer);
      clearTimeout(stall);
      v?.removeEventListener("pause", onPause);
      v?.removeEventListener("ended", onEnd);
      v?.removeEventListener("waiting", onWaiting);
      v?.removeEventListener("timeupdate", onTime);
      const id = session;
      // Record where they stopped before ending the session (the position is reported against it).
      closing.current = report().finally(() => {
        const stopped = id ? stop(id) : undefined;
        void qc.invalidateQueries({ queryKey: ["vod"] });
        return stopped;
      });
      hls?.destroy();
      if (v?.getAttribute("src")) {
        v.removeAttribute("src");
        v.load();
      }
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [sessionKey, pick]);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => e.key === "Escape" && (menu ? setMenu(false) : onBack());
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  });

  const chooseTrack = (kind: "audio" | "subtitle", id: number) => {
    setMenu(false);
    if (id !== (kind === "audio" ? tracks?.audioOn : tracks?.subtitleOn)) control.current?.[kind](id);
  };

  return (
    <div id="vod-player" className="on-black fixed inset-0 z-40 bg-black">
      <style>{cueCss("#vod-player video", resolveSubtitleStyle(me.data?.preferences?.subtitleStyle))}</style>
      <video ref={video} className="size-full object-contain" controls playsInline autoPlay aria-label={title ?? t("Video")} />
      {loading && !error && <div className="absolute inset-0 grid place-items-center text-sm text-muted">{t("Loading…")}</div>}
      <div className="absolute inset-x-0 top-0 flex items-center gap-3 bg-gradient-to-b from-black/80 to-transparent p-4">
        <button onClick={onBack} className="rounded-full bg-black/50 p-2" aria-label={backLabel}>
          <ChevronLeft className="size-5" />
        </button>
        <div className="min-w-0">
          <div className="truncate font-semibold">{title}</div>
          {subtitle && <div className="truncate text-xs text-muted">{subtitle}</div>}
        </div>
        {tracks && (tracks.audio.length > 1 || tracks.subtitles.length > 0) && (
          <button
            onClick={() => setMenu(!menu)}
            className="ml-auto rounded-full bg-black/50 p-2"
            aria-label={t("Audio and subtitles")}
            aria-expanded={menu}
          >
            <Captions className="size-5" />
          </button>
        )}
      </div>
      {menu && tracks && (
        <>
          <div className="absolute inset-0" onClick={() => setMenu(false)} />
          <div
            data-testid="vod-tracks"
            className="absolute top-16 right-4 max-h-[70vh] w-80 max-w-[calc(100vw-2rem)] overflow-y-auto rounded-lg border border-white/15 bg-black/85 p-2 text-sm text-white shadow-2xl backdrop-blur"
          >
            {tracks.audio.length > 0 && <MenuHeading>{t("Audio")}</MenuHeading>}
            {tracks.audio.map((a) => (
              <PlayerMenuItem key={a.id} active={a.id === tracks.audioOn} onClick={() => chooseTrack("audio", a.id)}>
                {a.label || t("Track {number}", { number: tracks.audio.indexOf(a) + 1 })}
              </PlayerMenuItem>
            ))}
            {tracks.subtitles.length > 0 && (
              <>
                <MenuHeading>{t("Subtitles")}</MenuHeading>
                <PlayerMenuItem active={tracks.subtitleOn < 0} onClick={() => chooseTrack("subtitle", -1)}>
                  {t("Off")}
                </PlayerMenuItem>
                {tracks.subtitles.map((x) => (
                  <PlayerMenuItem key={x.id} active={x.id === tracks.subtitleOn} onClick={() => chooseTrack("subtitle", x.id)}>
                    {x.label || t("Track {number}", { number: tracks.subtitles.indexOf(x) + 1 })}
                  </PlayerMenuItem>
                ))}
              </>
            )}
          </div>
        </>
      )}
      {error && <div className="absolute inset-x-0 bottom-24 text-center text-danger">{error}</div>}
      {overlay?.(time, duration)}
    </div>
  );
}

/** Full-screen playback of a film. */
export function VodPlayerPage({ movieId, startMs }: { movieId: number; startMs?: number }) {
  const movie = useQuery(vodMovieQuery(movieId));
  const navigate = useNavigate();
  const back = () => navigate({ to: "/vod/$movieId", params: { movieId: String(movieId) } });
  const m = movie.data;
  return (
    <VodVideo
      key={`movie-${movieId}`}
      sessionKey={`movie-${movieId}`}
      start={(pick) =>
        unwrap(
          api.POST("/livetv/vod/movies/{movieId}/play", {
            params: { path: { movieId } },
            // Films that are files are made into HLS for this browser (copied when it plays the codec),
            // starting where it plays from (Play from start: 0; otherwise the resume point).
            body: { profile: deviceProfile(), startMs, burnSubtitles: true, ...pick },
          }),
        )
      }
      startMs={startMs}
      title={m?.title ?? t("Movie")}
      subtitle={m ? [m.year, formatDuration(m.runtimeMs)].filter(Boolean).join(" · ") : undefined}
      onBack={back}
      backLabel={t("Back to the movie")}
    />
  );
}
