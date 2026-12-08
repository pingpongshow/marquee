import { useQuery } from "@tanstack/react-query";
import { Link } from "@tanstack/react-router";
import { ChevronRight, FolderPlus, LayoutList, UsersRound } from "lucide-react";
import { useState } from "react";
import { api, unwrap } from "@/api/client";
import { librariesQuery, meQuery } from "@/api/queries";
import { Alert, Button, Spinner } from "@/components/ui";
import { t, tn } from "@/i18n";
import { ContinueTile, HubItem, ViewMoreTile } from "./ContinueWatching";
import { EditHomeDialog } from "./EditHome";
import { GettingStarted } from "./GettingStarted";
import { seeAllTarget } from "./layout";
import { fetchHubs, hubsKey } from "../browse/watched";
import { isSuggestionRow } from "./layout";
import { VodSuggestionTile } from "../livetv/VodSuggestions";

export function HomePage() {
  const libraries = useQuery(librariesQuery);
  const me = useQuery(meQuery);
  const hubs = useQuery({ queryKey: hubsKey, queryFn: fetchHubs });
  const [editing, setEditing] = useState(false);
  if (libraries.isPending || hubs.isPending) return <Spinner />;

  if (!libraries.data?.length) {
    return (
      <div className="flex h-full flex-col items-center justify-center gap-4 p-8 text-center">
        <FolderPlus className="size-14 text-faint" aria-hidden />
        <h1 className="text-xl font-semibold">
          {t("Your server has no libraries yet")}
        </h1>
        <p className="max-w-md text-muted">
          {t("Add your movie, TV, anime and music folders and Marquee will organise them here.")}
        </p>
        {me.data?.isAdmin && (
          <Link to="/settings/$section" params={{ section: "libraries" }}>
            <Button variant="primary">{t("Add a library")}</Button>
          </Link>
        )}
      </div>
    );
  }

  return (
    <div className="space-y-10 py-6 lg:py-8">
      {me.data?.isAdmin && <GettingStarted />}
      <WatchTogetherBanner myId={me.data?.id} />
      {hubs.isError && (
        <div className="px-6 lg:px-8">
          <Alert tone="error">{t("Home didn't load: {error}", { error: hubs.error.message })}</Alert>
        </div>
      )}
      {hubs.data?.map((hub) => {
        const wide = hub.id === "continue-watching";
        // Continue Watching: entries holds the library's and on-demand titles together.
        const entries = wide ? hub.entries : undefined;
        // Watch on VOD: films and series on demand picked for you (items is empty).
        const vod = hub.vodEntries;
        if (vod && !vod.length) return null;
        // Suggestion rows: library titles and on-demand ones (marked VOD) together.
        const mixed = hub.mixedEntries;
        if (mixed && !mixed.length) return null;
        return (
          <section key={hub.id}>
            <div className="mb-3 flex items-center gap-3 px-6 lg:px-8">
              <h2 className="min-w-0 truncate text-lg font-semibold">{hub.title}</h2>
              <Link
                {...seeAllTarget(hub)}
                className="ml-auto flex shrink-0 items-center gap-0.5 text-sm font-medium text-muted hover:text-accent"
                aria-label={t("See all of {title}", { title: hub.title })}
              >
                {t("See all")} <ChevronRight className="size-4" aria-hidden />
              </Link>
            </div>
            {/* A row scrolls sideways only, and keeps a sideways swipe to itself: on a phone a
                vertical swipe that starts on it must go straight to the page. */}
            <ul className="flex gap-4 overflow-x-auto overflow-y-hidden overscroll-x-contain px-6 pb-2 lg:px-8">
              {mixed
                ? mixed.map((e) =>
                    e.vod ? (
                      <VodSuggestionTile key={e.key} s={e.vod} badge watchlist={hub.id === "watchlist"} />
                    ) : e.item ? (
                      <HubItem key={e.key} it={e.item} wide={false} continueWatching={false} suggestion={isSuggestionRow(hub.id)} />
                    ) : null,
                  )
                : vod
                ? vod.map((s) => <VodSuggestionTile key={s.key} s={s} />)
                : entries
                ? entries.map((e) => <ContinueTile key={e.key} e={e} />)
                : hub.items.map((it) => (
                    <HubItem key={it.id} it={it} wide={wide} continueWatching={wide} suggestion={isSuggestionRow(hub.id)} />
                  ))}
              {entries && (hub.total ?? 0) > entries.length && <ViewMoreTile total={hub.total ?? 0} />}
            </ul>
          </section>
        );
      })}
      {hubs.data?.length === 0 && (
        <p className="px-8 text-muted">
          {t("Nothing here yet. Libraries are still being scanned.")}
        </p>
      )}
      <div className="flex justify-center px-6 lg:px-8">
        <Button variant="ghost" size="sm" onClick={() => setEditing(true)}>
          <LayoutList className="size-4" /> {t("Edit Home")}
        </Button>
      </div>
      {editing && <EditHomeDialog onClose={() => setEditing(false)} />}
    </div>
  );
}

/** Groups others are watching in (SyncPlay), with a Join button. */
function WatchTogetherBanner({ myId }: { myId?: number }) {
  const groups = useQuery({
    queryKey: ["syncplay", "groups"],
    queryFn: () => unwrap(api.GET("/syncplay/groups")),
    refetchInterval: 15_000,
  });
  const open =
    groups.data?.filter((g) => !g.members.some((m) => m.userId === myId)) ?? [];
  if (!open.length) return null;
  return (
    <div className="space-y-2 px-6 lg:px-8">
      {open.map((g) => (
        <div
          key={g.id}
          className="flex items-center gap-3 rounded-lg border border-accent/40 bg-accent/10 px-4 py-3"
        >
          <UsersRound className="size-5 text-accent" aria-hidden />
          <div className="min-w-0 flex-1">
            <div className="truncate font-medium">{g.title}</div>
            <div className="truncate text-sm text-muted">
              {tn("{names} is watching together", "{names} are watching together", g.members.length, { names: g.members.map((m) => m.name).join(", ") })}
            </div>
          </div>
          <Link
            to="/play/$itemId"
            params={{ itemId: String(g.itemId) }}
            search={{ g: g.id }}
          >
            <Button variant="primary">{t("Join")}</Button>
          </Link>
        </div>
      ))}
    </div>
  );
}
