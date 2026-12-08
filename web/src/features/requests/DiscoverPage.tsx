import { useInfiniteQuery, useQuery } from "@tanstack/react-query";
import { Link } from "@tanstack/react-router";
import { clsx } from "clsx";
import { Search, X } from "lucide-react";
import { useEffect, useMemo, useRef, useState } from "react";
import { api, unwrap } from "@/api/client";
import {
  Alert,
  Button,
  Dialog,
  Input,
  Select,
  Spinner,
} from "@/components/ui";
import {
  availabilityLabel,
  type DiscoverItem,
  requestsStatusQuery,
} from "./api";
import { RequestDialog } from "./RequestDialog";
import { DownloadFromVod } from "./DownloadFromVod";
import { WatchOnVod } from "./WatchOnVod";
import { t, tk } from "@/i18n";

const categories = [
  { id: "trending", label: tk("Trending") },
  { id: "movies", label: tk("Movies") },
  { id: "tv", label: tk("TV Shows") },
  { id: "upcoming", label: tk("Upcoming movies") },
  { id: "upcoming_tv", label: tk("Upcoming shows") },
] as const;

const sorts = [
  { id: "popular", label: tk("Popular") },
  { id: "rating", label: tk("Top rated") },
  { id: "newest", label: tk("Newest") },
  { id: "title", label: tk("A–Z") },
] as const;
type Sort = (typeof sorts)[number]["id"];

/** Discover (REQ-1, REQ-2): find titles that aren't here and ask for them. */
export function DiscoverPage() {
  const status = useQuery(requestsStatusQuery);
  const [q, setQ] = useState("");
  const [term, setTerm] = useState("");
  const [category, setCategory] =
    useState<(typeof categories)[number]["id"]>("trending");
  const [picked, setPicked] = useState<DiscoverItem | null>(null);
  const [network, setNetwork] = useState<number | null>(null);
  const [studio, setStudio] = useState<number | null>(null);
  const [genre, setGenre] = useState<number | null>(null);
  const [sort, setSort] = useState<Sort>("popular");
  const browsing = category === "movies" || category === "tv";
  const filters = useQuery({
    queryKey: ["requests", "filters"],
    queryFn: () => unwrap(api.GET("/requests/discover/filters")),
    staleTime: 3_600_000,
    enabled: !!status.data?.enabled && !!status.data?.canRequest,
  });
  const pickCategory = (c: (typeof categories)[number]["id"]) => {
    setCategory(c);
    setNetwork(null);
    setStudio(null);
    setGenre(null);
    setSort("popular");
  };
  const [viewing, setViewing] = useState<DiscoverItem | null>(null);
  useEffect(() => {
    const t = setTimeout(() => setTerm(q.trim()), 350);
    return () => clearTimeout(t);
  }, [q]);
  // Pages load as you scroll (Seerr has thousands of titles per list).
  const results = useInfiniteQuery({
    queryKey: [
      "requests",
      "discover",
      term,
      category,
      network,
      studio,
      genre,
      sort,
    ],
    queryFn: ({ pageParam }) =>
      term
        ? unwrap(
            api.GET("/requests/search", {
              params: { query: { q: term, page: pageParam } },
            }),
          )
        : unwrap(
            api.GET("/requests/discover", {
              params: {
                query: {
                  category,
                  page: pageParam,
                  ...(browsing
                    ? {
                        network: network ?? undefined,
                        studio: studio ?? undefined,
                        genre: genre ?? undefined,
                        sort,
                      }
                    : {}),
                },
              },
            }),
          ),
    initialPageParam: 1,
    getNextPageParam: (last) =>
      last.page < last.totalPages ? last.page + 1 : undefined,
    enabled: !!status.data?.enabled && !!status.data?.canRequest,
  });
  const list = useMemo(() => {
    // Pages can overlap as lists shift; show each title once.
    const seen = new Set<string>();
    return (results.data?.pages ?? [])
      .flatMap((p) => p.results)
      .filter((it) => {
        const k = `${it.mediaType}-${it.tmdbId}`;
        if (seen.has(k)) return false;
        seen.add(k);
        return true;
      });
  }, [results.data]);
  const more = useRef<HTMLDivElement>(null);
  const { hasNextPage, isFetchingNextPage, fetchNextPage } = results;
  useEffect(() => {
    const el = more.current;
    if (!el || !hasNextPage) return;
    const io = new IntersectionObserver(
      (e) => {
        if (e[0]?.isIntersecting && !isFetchingNextPage) void fetchNextPage();
      },
      { rootMargin: "600px" },
    );
    io.observe(el);
    return () => io.disconnect();
  }, [hasNextPage, isFetchingNextPage, fetchNextPage, list.length]);

  if (status.isPending) return <Spinner />;
  if (!status.data?.enabled)
    return (
      <Alert>
        {t("Requests aren't set up on this server yet. An admin can connect Seerr in Settings → Requests.")}
      </Alert>
    );
  if (!status.data.canRequest)
    return <Alert>{t("Ask an admin to let you request movies and shows.")}</Alert>;

  return (
    <div className="space-y-6 p-4 lg:p-6">
      <div className="flex flex-wrap items-center gap-3">
        <h1 className="text-2xl font-bold">{t("Discover")}</h1>
        <div className="relative ml-auto w-full max-w-md">
          <Search
            className="absolute top-1/2 left-3 size-4 -translate-y-1/2 text-faint"
            aria-hidden
          />
          <Input
            value={q}
            onChange={(e) => setQ(e.target.value)}
            placeholder={t("Find a movie or show to request…")}
            className="pl-9"
            aria-label={t("Find a title to request")}
          />
          {q && (
            <button
              className="absolute top-1/2 right-2 -translate-y-1/2 text-faint"
              onClick={() => setQ("")}
              aria-label={t("Clear")}
            >
              <X className="size-4" />
            </button>
          )}
        </div>
      </div>
      {!term && (
        <div className="flex flex-wrap gap-2" role="tablist">
          {categories.map((c) => (
            <button
              key={c.id}
              role="tab"
              aria-selected={category === c.id}
              onClick={() => pickCategory(c.id)}
              className={clsx(
                "rounded-full px-4 py-1.5 text-sm",
                category === c.id
                  ? "bg-accent text-on-accent font-medium"
                  : "bg-surface-2 text-muted hover:text-text",
              )}
            >
              {t(c.label)}
            </button>
          ))}
        </div>
      )}
      {!term && browsing && (
        <div className="grid grid-cols-2 gap-3 sm:flex sm:flex-wrap">
          {category === "tv" ? (
            <FilterSelect
              label={t("Network")}
              value={network}
              onChange={setNetwork}
              options={filters.data?.networks ?? []}
              all={t("All networks")}
            />
          ) : (
            <FilterSelect
              label={t("Studio")}
              value={studio}
              onChange={setStudio}
              options={filters.data?.studios ?? []}
              all={t("All studios")}
            />
          )}
          <FilterSelect
            label={t("Genre")}
            value={genre}
            onChange={setGenre}
            options={
              (category === "tv"
                ? filters.data?.tvGenres
                : filters.data?.movieGenres) ?? []
            }
            all={t("All genres")}
          />
          <div className="sm:w-40">
            <Select
              aria-label={t("Sort")}
              value={sort}
              onChange={(e) => setSort(e.target.value as Sort)}
            >
              {sorts.map((o) => (
                <option key={o.id} value={o.id}>
                  {t(o.label)}
                </option>
              ))}
            </Select>
          </div>
        </div>
      )}
      {results.isPending ? (
        <Spinner />
      ) : results.error ? (
        <Alert tone="error">{results.error.message}</Alert>
      ) : (
        <>
          <div className="grid grid-cols-[repeat(auto-fill,minmax(140px,1fr))] gap-4">
            {list.map((it) => (
              <Card
                key={`${it.mediaType}-${it.tmdbId}`}
                item={it}
                onRequest={() => setPicked(it)}
                onOpen={() => setViewing(it)}
              />
            ))}
          </div>
          {list.length === 0 && <p className="text-muted">{t("Nothing found.")}</p>}
          <div ref={more} className="flex justify-center py-4">
            {results.isFetchingNextPage ? (
              <Spinner />
            ) : (
              results.hasNextPage && (
                <Button variant="ghost" onClick={() => results.fetchNextPage()}>
                  {t("Load more")}
                </Button>
              )
            )}
          </div>
        </>
      )}
      {picked && (
        <RequestDialog item={picked} onClose={() => setPicked(null)} />
      )}
      {viewing && (
        <DetailsDialog
          item={viewing}
          onClose={() => setViewing(null)}
          onRequest={() => {
            setPicked(viewing);
            setViewing(null);
          }}
        />
      )}
    </div>
  );
}

const requestable = (item: DiscoverItem) =>
  item.availability === "none" ||
  (item.mediaType === "tv" && item.availability === "partial");

/** A title's description, with Request or Open (REQ-2). */
function DetailsDialog({
  item,
  onClose,
  onRequest,
}: {
  item: DiscoverItem;
  onClose: () => void;
  onRequest: () => void;
}) {
  const label = availabilityLabel[item.availability];
  return (
    <Dialog
      open
      onClose={onClose}
      title={item.title}
      footer={
        <>
          <Button variant="ghost" onClick={onClose}>
            {t("Close")}
          </Button>
          {item.itemId ? (
            <Link
              to="/item/$itemId"
              params={{ itemId: String(item.itemId) }}
              className="rounded-md bg-accent px-4 py-2 text-sm font-medium text-on-accent"
            >
              {t("Open in library")}
            </Link>
          ) : null}
          <WatchOnVod item={item} />
          <DownloadFromVod item={item} />
          {requestable(item) && (
            <Button variant={item.vod ? "secondary" : "primary"} onClick={onRequest}>
              {t("Request")}
            </Button>
          )}
        </>
      }
    >
      <div className="space-y-4">
        {item.backdropUrl && (
          <img
            src={item.backdropUrl}
            alt=""
            className="aspect-video w-full rounded-md object-cover"
          />
        )}
        <div className="flex gap-4">
          {item.posterUrl && !item.backdropUrl && (
            <img
              src={item.posterUrl}
              alt=""
              className="w-28 shrink-0 rounded-md object-cover"
            />
          )}
          <div className="space-y-2">
            <p className="text-sm text-muted">
              {[item.year, item.mediaType === "tv" ? t("Series") : t("Movie"), label && t(label)]
                .filter(Boolean)
                .join(" · ")}
            </p>
            <TitleRatings item={item} />
            <p className="text-sm leading-relaxed">
              {item.overview || t("No description available.")}
            </p>
          </div>
        </div>
      </div>
    </Dialog>
  );
}

/** Critic and audience ratings: Rotten Tomatoes, IMDb and TMDB, where known. */
function TitleRatings({ item }: { item: DiscoverItem }) {
  const ratings = useQuery({
    queryKey: ["requests", "ratings", item.mediaType, item.tmdbId],
    queryFn: () =>
      unwrap(
        api.GET("/requests/ratings/{mediaType}/{tmdbId}", {
          params: { path: { mediaType: item.mediaType, tmdbId: item.tmdbId } },
        }),
      ),
    staleTime: 24 * 3_600_000,
  });
  const rt = ratings.data?.rottenTomatoes;
  const imdb = ratings.data?.imdb;
  const chips: {
    label: string;
    value: string;
    title?: string;
    url?: string;
  }[] = [];
  if (rt?.criticsScore != null)
    chips.push({
      label: t("Critics"),
      value: `${rt.criticsScore}%`,
      title: rt.criticsRating
        ? `Rotten Tomatoes: ${rt.criticsRating}`
        : "Rotten Tomatoes",
      url: rt.url,
    });
  if (rt?.audienceScore != null)
    chips.push({
      label: t("Audience"),
      value: `${rt.audienceScore}%`,
      title: t("Rotten Tomatoes audience score"),
      url: rt.url,
    });
  if (imdb?.rating != null)
    chips.push({ label: "IMDb", value: imdb.rating.toFixed(1), url: imdb.url });
  if (item.tmdbRating)
    chips.push({ label: "TMDB", value: item.tmdbRating.toFixed(1) });
  if (!chips.length) return ratings.isPending ? <div className="h-7" /> : null;
  return (
    <div className="flex flex-wrap gap-2">
      {chips.map((c) => {
        const body = (
          <>
            <span className="text-faint">{c.label}</span>{" "}
            <span className="font-semibold">{c.value}</span>
          </>
        );
        return c.url ? (
          <a
            key={c.label}
            href={c.url}
            target="_blank"
            rel="noreferrer"
            title={c.title}
            className="rounded bg-surface-2 px-2 py-1 text-xs hover:bg-surface-3"
          >
            {body}
          </a>
        ) : (
          <span
            key={c.label}
            title={c.title}
            className="rounded bg-surface-2 px-2 py-1 text-xs"
          >
            {body}
          </span>
        );
      })}
    </div>
  );
}

function FilterSelect({
  label,
  value,
  onChange,
  options,
  all,
}: {
  label: string;
  value: number | null;
  onChange: (v: number | null) => void;
  options: { id: number; name: string }[];
  all: string;
}) {
  return (
    <div className="sm:w-48">
      <Select
        aria-label={label}
        value={value ?? ""}
        onChange={(e) =>
          onChange(e.target.value ? Number(e.target.value) : null)
        }
      >
        <option value="">{all}</option>
        {options.map((o) => (
          <option key={o.id} value={o.id}>
            {o.name}
          </option>
        ))}
      </Select>
    </div>
  );
}

function Card({
  item,
  onRequest,
  onOpen,
}: {
  item: DiscoverItem;
  onRequest: () => void;
  onOpen: () => void;
}) {
  const label = availabilityLabel[item.availability];
  const poster = (
    <div className="relative aspect-[2/3] overflow-hidden rounded-md bg-surface-2">
      {item.posterUrl ? (
        <img
          src={item.posterUrl}
          alt=""
          loading="lazy"
          className="size-full object-cover"
        />
      ) : (
        <div className="p-2 text-sm text-muted">{item.title}</div>
      )}
      {label && (
        <span
          className={clsx(
            "absolute top-1.5 left-1.5 rounded px-1.5 py-0.5 text-[11px] font-medium",
            item.availability === "available"
              ? "bg-green-600 text-white"
              : "bg-black/70 text-white",
          )}
        >
          {t(label)}
        </span>
      )}
    </div>
  );
  return (
    <div className="space-y-1.5">
      <button
        type="button"
        className="block w-full text-left"
        onClick={onOpen}
        aria-label={t("About {title}", { title: item.title })}
      >
        {poster}
      </button>
      <div className="truncate text-sm font-medium" title={item.title}>
        {item.title}
      </div>
      <div className="truncate text-xs text-faint">
        {[item.year, item.mediaType === "tv" ? t("Series") : t("Movie")]
          .filter(Boolean)
          .join(" · ")}
      </div>
      {/* Stacked under the details so they never crowd them; the server leaves VOD off
          what the library already has all of. */}
      {(item.vod || requestable(item)) && (
        <div className="flex flex-col gap-1 pt-0.5">
          <WatchOnVod item={item} size="xs" />
          <DownloadFromVod item={item} size="xs" />
          {requestable(item) && (
            <button
              type="button"
              onClick={onRequest}
              className={clsx(
                "rounded px-2 py-0.5 text-[11px] font-medium",
                item.vod ? "bg-surface-3 text-text hover:bg-border" : "bg-accent text-on-accent hover:brightness-110",
              )}
            >
              {t("Request")}
            </button>
          )}
        </div>
      )}
    </div>
  );
}
