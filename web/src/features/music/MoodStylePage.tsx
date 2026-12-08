import { useQuery } from "@tanstack/react-query";
import { Link, useParams } from "@tanstack/react-router";
import { Loader2, Play, Radio } from "lucide-react";
import { api, unwrap } from "@/api/client";
import { Alert, Spinner } from "@/components/ui";
import { t } from "@/i18n";
import { Poster } from "../browse/Poster";
import { useMusicActions } from "../player/MusicPlayer";
import { formatTrackTime } from "../browse/format";
import { TrackRadioButton } from "./RadioButtons";
import { useRadio } from "./useRadio";

/** A mood or style (genre) of a music library (MUSIC-18): its radio, albums and a track sampler. */
export function MoodStylePage() {
  const { libraryId, kind, name } = useParams({
    from: "/music/$libraryId/$kind/$name",
  });
  const lib = Number(libraryId);
  // The router has already decoded the parameter (decoding again breaks names with "%").
  const value = name;
  const isMood = kind === "mood";
  // A mood is one of Discover's, shown in the app's language; a style is the library's own.
  const shown = isMood ? t(value) : value;
  const seed = isMood
    ? ({ seed: "mood", value: value.toLowerCase(), libraryId: lib } as const)
    : ({ seed: "genre", value, libraryId: lib } as const);
  const radio = useRadio();
  const music = useMusicActions();
  // A taste of the station: its first tracks, shown as a list (and their albums for moods).
  const sampler = useQuery({
    queryKey: ["music", "sampler", kind, value, lib],
    queryFn: () =>
      unwrap(api.POST("/music/radio", { body: { ...seed, limit: 30 } })),
    staleTime: 10 * 60_000,
  });
  const albums = useQuery({
    queryKey: ["music", "style-albums", lib, value],
    queryFn: () =>
      unwrap(
        api.GET("/libraries/{libraryId}/items", {
          params: {
            path: { libraryId: lib },
            query: { type: "album", genre: value, sort: "-rating", limit: 60 },
          },
        }),
      ),
    enabled: !isMood,
  });
  const tracks = sampler.data?.items ?? [];
  const moodAlbums = isMood
    ? [
        ...new Map(
          tracks.filter((t) => t.parentId).map((t) => [t.parentId, t]),
        ).values(),
      ].slice(0, 18)
    : [];

  return (
    <div className="space-y-8 p-4 lg:p-8">
      <header className="flex flex-wrap items-end gap-4">
        <div>
          <div className="text-xs font-semibold tracking-wider text-accent uppercase">
            {isMood ? t("Mood") : t("Style")}
          </div>
          <h1 className="text-3xl font-bold">{shown}</h1>
        </div>
        <button
          onClick={() => radio.mutate(seed)}
          disabled={radio.isPending}
          className="ml-auto flex h-11 items-center gap-2 rounded-full bg-accent px-6 font-medium text-on-accent disabled:opacity-50"
        >
          {radio.isPending ? (
            <Loader2 className="size-4 animate-spin" />
          ) : (
            <Radio className="size-4" />
          )}{" "}
          {t("Play {name} Radio", { name: shown })}
        </button>
      </header>
      {(radio.error ?? sampler.error) && (
        <Alert tone="error">{(radio.error ?? sampler.error)!.message}</Alert>
      )}

      {!isMood && (
        <section>
          <h2 className="mb-3 text-lg font-semibold">{t("Albums")}</h2>
          {albums.isPending ? (
            <Spinner />
          ) : (
            <ul className="grid grid-cols-[repeat(auto-fill,minmax(150px,1fr))] gap-4">
              {albums.data?.items.map((a) => (
                <li key={a.id}>
                  <Link
                    to="/item/$itemId"
                    params={{ itemId: String(a.id) }}
                    className="block space-y-1.5"
                  >
                    <Poster item={a} shape="square" width={300} />
                    <div className="truncate text-sm font-medium">
                      {a.title}
                    </div>
                    <div className="truncate text-xs text-muted">
                      {a.parentTitle ?? a.year}
                    </div>
                  </Link>
                </li>
              ))}
              {albums.data?.items.length === 0 && (
                <p className="text-muted">{t("No albums are tagged {name}.", { name: value })}</p>
              )}
            </ul>
          )}
        </section>
      )}

      {isMood && moodAlbums.length > 0 && (
        <section>
          <h2 className="mb-3 text-lg font-semibold">{t("Albums with this feel")}</h2>
          <ul className="flex gap-4 overflow-x-auto overflow-y-hidden overscroll-x-contain pb-2">
            {moodAlbums.map((t) => (
              <li key={t.parentId} className="w-40 shrink-0">
                <Link
                  to="/item/$itemId"
                  params={{ itemId: String(t.parentId) }}
                  className="block space-y-1.5"
                >
                  <Poster
                    item={{
                      ...t,
                      title: t.parentTitle ?? t.title,
                      type: "album",
                    }}
                    shape="square"
                    width={300}
                  />
                  <div className="truncate text-sm font-medium">
                    {t.parentTitle}
                  </div>
                  <div className="truncate text-xs text-muted">
                    {t.artistCredit ?? t.grandparentTitle}
                  </div>
                </Link>
              </li>
            ))}
          </ul>
        </section>
      )}

      <section>
        <h2 className="mb-3 text-lg font-semibold">
          {isMood ? t("Tracks") : t("A taste of {name}", { name: value })}
        </h2>
        {sampler.isPending ? (
          <Spinner />
        ) : (
          <ol className="divide-y divide-border rounded-lg bg-surface">
            {tracks.map((track, i) => (
              <li key={track.id} className="flex items-center gap-1 pr-3 hover:bg-surface-2">
                <button
                  onClick={() =>
                    music.play(tracks, i, {
                      source: isMood ? shown : t("{name} Radio", { name: value }),
                      station: true,
                    })
                  }
                  className="flex min-w-0 flex-1 items-center gap-3 px-3 py-2 text-left"
                >
                  <span className="w-6 text-right text-xs text-faint">
                    {i + 1}
                  </span>
                  <Poster
                    item={track}
                    shape="square"
                    width={80}
                    compact
                    className="!w-10 shrink-0"
                  />
                  <span className="min-w-0 flex-1">
                    <span className="block truncate text-sm font-medium">
                      {track.title}
                    </span>
                    <span className="block truncate text-xs text-muted">
                      {track.artistCredit ?? track.grandparentTitle} · {track.parentTitle}
                    </span>
                  </span>
                  <span className="text-xs text-faint">
                    {track.durationMs ? formatTrackTime(track.durationMs) : ""}
                  </span>
                  <Play className="size-4 text-muted" aria-hidden />
                </button>
                <TrackRadioButton item={track} />
              </li>
            ))}
          </ol>
        )}
      </section>
    </div>
  );
}
