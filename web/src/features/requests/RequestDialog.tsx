import { useQuery } from "@tanstack/react-query";
import { useState } from "react";
import { api, unwrap } from "@/api/client";
import { Alert, Button, Dialog, Spinner } from "@/components/ui";
import { useLater } from "@/lib/useLater";
import { t, tn } from "@/i18n";
import { availabilityLabel, type DiscoverItem, requestsStatusQuery, useRequestAction } from "./api";
import { DownloadFromVod } from "./DownloadFromVod";
import { WatchOnVod } from "./WatchOnVod";

/** Ask for a movie, or chosen seasons of a show. An admin approves it before it goes to Seerr,
 * unless the person's requests are approved automatically. */
export function RequestDialog({
  item,
  onClose,
}: {
  item: DiscoverItem;
  onClose: () => void;
}) {
  const status = useQuery(requestsStatusQuery);
  const show = useQuery({
    queryKey: ["requests", "tv", item.tmdbId],
    queryFn: () =>
      unwrap(
        api.GET("/requests/tv/{tmdbId}", {
          params: { path: { tmdbId: item.tmdbId } },
        }),
      ),
    enabled: item.mediaType === "tv",
  });
  const open = (show.data?.seasons ?? []).filter(
    (s) => s.availability === "none",
  );
  const [picked, setPicked] = useState<Set<number> | null>(null);
  const later = useLater();
  const chosen = picked ?? new Set(open.map((s) => s.number));
  const create = useRequestAction(() =>
    unwrap(
      api.POST("/requests", {
        body: {
          tmdbId: item.tmdbId,
          mediaType: item.mediaType,
          seasons: item.mediaType === "tv" ? [...chosen] : undefined,
        },
      }),
    ),
  );
  return (
    <Dialog
      open
      onClose={onClose}
      title={t("Request {title}", { title: item.title })}
      footer={
        <>
          <Button variant="ghost" onClick={onClose}>
            {t("Cancel")}
          </Button>
          <Button
            variant="primary"
            disabled={
              create.isPending ||
              create.isSuccess ||
              (item.mediaType === "tv" && chosen.size === 0)
            }
            onClick={() =>
              create.mutate(undefined, {
                onSuccess: () => later(onClose, 1200),
              })
            }
          >
            {create.isPending ? t("Requesting…") : t("Request")}
          </Button>
        </>
      }
    >
      <div className="flex gap-4">
        {item.posterUrl && (
          <img
            src={item.posterUrl}
            alt=""
            className="w-28 shrink-0 rounded-md"
          />
        )}
        <div className="space-y-3 text-sm">
          <p className="text-muted">
            {[item.year, item.mediaType === "tv" ? t("Series") : t("Movie")]
              .filter(Boolean)
              .join(" · ")}
          </p>
          {item.overview && <p className="line-clamp-6">{item.overview}</p>}
          {item.vod && (
            <div className="flex flex-wrap items-center gap-3 rounded-md bg-accent/10 p-3">
              <span>{t("It's on VOD now: no need to wait.")}</span>
              <WatchOnVod item={item} />
              <DownloadFromVod item={item} />
            </div>
          )}
          <p className="text-faint">
            {status.data?.autoApproved
              ? t("Requests go straight to Seerr to be downloaded.")
              : t("An admin approves requests before they're downloaded.")}
          </p>
        </div>
      </div>
      {item.mediaType === "tv" &&
        (show.isPending ? (
          <Spinner />
        ) : show.isError ? (
          // Without its seasons there's nothing to choose, and no reason shown for it.
          <div className="mt-4">
            <Alert tone="error">
              <div className="flex flex-wrap items-center justify-between gap-3">
                <span>{t("Couldn't load the seasons. {error}", { error: show.error.message })}</span>
                <Button size="sm" onClick={() => void show.refetch()}>
                  {t("Try again")}
                </Button>
              </div>
            </Alert>
          </div>
        ) : (
          <fieldset className="mt-4 grid gap-2 sm:grid-cols-2">
            <legend className="mb-2 text-sm font-medium">{t("Seasons")}</legend>
            {show.data?.seasons.map((s) => {
              const can = s.availability === "none";
              return (
                <label
                  key={s.number}
                  className="flex items-center gap-2 rounded-md bg-surface-2 px-3 py-2 text-sm"
                >
                  <input
                    type="checkbox"
                    className="size-4 accent-[var(--color-accent)]"
                    disabled={!can}
                    checked={can && chosen.has(s.number)}
                    onChange={(e) => {
                      const next = new Set(chosen);
                      if (e.target.checked) next.add(s.number);
                      else next.delete(s.number);
                      setPicked(next);
                    }}
                  />
                  <span>{s.name ?? t("Season {number}", { number: s.number })}</span>
                  <span className="ml-auto text-xs text-faint">
                    {can
                      ? s.episodeCount != null
                        ? tn("{count} episode", "{count} episodes", s.episodeCount)
                        : t("? episodes")
                      : t(availabilityLabel[s.availability])}
                  </span>
                </label>
              );
            })}
          </fieldset>
        ))}
      {create.isSuccess && (
        <Alert tone="success">{t("Request sent.")}</Alert>
      )}
      {create.error && <Alert tone="error">{create.error.message}</Alert>}
    </Dialog>
  );
}
