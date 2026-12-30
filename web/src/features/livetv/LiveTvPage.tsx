import { useQuery } from "@tanstack/react-query";
import { Link, useNavigate, useSearch } from "@tanstack/react-router";
import { clsx } from "clsx";
import {
  ChevronLeft,
  ChevronRight,
  Eye,
  Heart,
  Maximize2,
  Volume2,
  VolumeX,
} from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { meQuery } from "@/api/queries";
import { Alert, Button, Select, Spinner } from "@/components/ui";
import { formatTrackTime } from "@/features/browse/format";
import { locale, t, tn } from "@/i18n";
import {
  type LiveChannel,
  type LiveFilter,
  type LiveProgramme,
  liveChannelsQuery,
  liveGroupsQuery,
  liveGuideQuery,
  liveStatusQuery,
  minutesLeft,
  timeLabel,
  useFavorite,
  useHideChannel,
  type Recording,
  type RecordingOwner,
  ownRecordingRulesQuery,
  ownRecordingsQuery,
  recordingsQuery,
  recordingUsageQuery,
  usageLabel,
  formatSize,
  useCancelRecording,
  useDeleteRule,
  useSchedule,
  useStopRecording,
  stopDeleteConfirm,
  recordingProgress,
} from "./api";
import { LivePlayer } from "./LivePlayer";
import { vodFollowsQuery } from "./vodApi";
import {
  canRemove,
  commercialsText,
  removeConfirm,
  restoreConfirm,
  useRemoveCommercials,
  useRestoreCommercials,
  type CommercialScan,
} from "./commercials";
import type { LiveTab } from "@/app/router";
import { ignoreShortcut } from "@/lib/keys";

const PX_PER_MIN = 6; // 30 minutes = 180 px
const WINDOW_HOURS = 6;
const ROW = 72;
const CHANNEL_COL = 132;

/** Live TV (LIVE-2): a guide and What's On, with a live preview. VOD has its own page (LIVE-6). */
export function LiveTvPage() {
  const status = useQuery(liveStatusQuery);
  const liveOn = !!status.data?.enabled;
  const groups = useQuery({ ...liveGroupsQuery, enabled: liveOn });
  const tabs: LiveTab[] = [
    ...(liveOn ? (["guide", "now"] as const) : []),
    // Older servers don't send canViewRecordings: recording implied seeing recordings.
    ...(liveOn && (status.data?.canViewRecordings ?? status.data?.canRecord)
      ? (["recordings"] as const)
      : []),
  ];
  // The tab is in the address, so Back returns to the same tab.
  const search = useSearch({ from: "/livetv" });
  const tab: LiveTab =
    search.tab && tabs.includes(search.tab) ? search.tab : (tabs[0] ?? "guide");
  const [chosenFilter, setFilter] = useState<LiveFilter>(
    () => localStorageGet("marquee.livetv.filter") ?? "all",
  );
  // A remembered group that no longer exists would leave an empty guide under a select
  // showing "All channels": it means all channels.
  const filter =
    groups.data &&
    !["all", "favorites", "recent", "hidden"].includes(chosenFilter) &&
    !groups.data.some((g) => g.name === chosenFilter)
      ? "all"
      : chosenFilter;
  const channels = useQuery({ ...liveChannelsQuery(filter), enabled: liveOn });
  const [preview, setPreview] = useState<number | null>(null);
  const [muted, setMuted] = useState(true);
  // The preview's error, with the channel it came from (it belongs to that channel only).
  const [previewFailure, setPreviewFailure] = useState<{ id: number; error: string | null }>();
  const navigate = useNavigate();
  const setTab = (t: LiveTab) =>
    navigate({ to: "/livetv", search: { tab: t }, replace: true });
  useEffect(() => localStorageSet("marquee.livetv.filter", chosenFilter), [chosenFilter]);
  // The preview starts on a channel that can be tuned (at a source's connection limit, the
  // others can't).
  const current =
    channels.data?.find((c) => c.id === preview) ??
    channels.data?.find((c) => c.available !== false) ??
    channels.data?.[0];
  const canViewRecordings = !!(
    status.data?.canViewRecordings ?? status.data?.canRecord
  );
  const previewError =
    current && previewFailure?.id === current.id ? previewFailure.error : null;

  if (status.isPending) return <Spinner />;
  if (status.isError)
    return (
      <div className="p-6">
        <Alert tone="error">{status.error.message}</Alert>
      </div>
    );
  if (!tabs.length)
    return (
      <div className="p-6">
        <Alert>
          {t(
            "Live TV isn't available: there are no channels you can watch. An admin can add an M3U playlist or Dispatcharr in Settings → Live TV.",
          )}
        </Alert>
      </div>
    );

  return (
    <div className="space-y-4 p-4 lg:p-6">
      <div className="flex flex-wrap items-center gap-3">
        <h1 className="text-2xl font-bold whitespace-nowrap">{t("Live TV")}</h1>
        {/* Longer names (other languages) scroll sideways rather than wrapping inside a tab. */}
        <div className="flex max-w-full min-w-0 gap-1 overflow-x-auto sm:ml-4" role="tablist">
          {tabs.map((tb) => (
            <button
              key={tb}
              role="tab"
              aria-selected={tab === tb}
              onClick={() => setTab(tb)}
              className={clsx(
                "shrink-0 rounded-full px-4 py-1.5 text-sm font-medium whitespace-nowrap",
                tab === tb
                  ? "border border-text text-text"
                  : "text-muted hover:text-text",
              )}
            >
              {tb === "guide"
                ? t("Guide")
                : tb === "now"
                  ? t("What's On")
                  : t("Recordings")}
            </button>
          ))}
        </div>
        <div
          className={clsx(
            "w-full shrink-0 sm:ml-auto sm:w-48",
            tab === "recordings" && "hidden sm:invisible sm:block",
          )}
        >
          <Select
            value={filter}
            onChange={(e) => setFilter(e.target.value)}
            aria-label={t("Channels to show")}
          >
            <option value="all">{t("All channels")}</option>
            <option value="favorites">{t("Favorites")}</option>
            <option value="recent">{t("Recently watched")}</option>
            <option value="hidden">{t("Hidden channels")}</option>
            {groups.data?.map((g) => (
              <option key={g.name} value={g.name}>
                {g.name} ({g.channels})
              </option>
            ))}
          </Select>
        </div>
      </div>

      {liveOn && canViewRecordings && <RecordingNow />}

      {current && tab !== "recordings" && (
        <div className="on-black relative mx-auto aspect-video max-h-[42vh] overflow-hidden rounded-lg bg-black">
          {current.available === false ? (
            <div className="grid size-full place-items-center p-6 text-center text-sm text-muted">
              {current.unavailableReason ?? t("This channel isn't available right now.")}
            </div>
          ) : (
            <LivePlayer
              key={current.id}
              channelId={current.id}
              muted={muted}
              className="size-full"
              onError={(error) => setPreviewFailure({ id: current.id, error })}
              onTaken={() => setMuted(true)}
            />
          )}
          <button
            className="absolute top-3 left-3 rounded-full bg-black/60 p-2"
            onClick={() => setMuted((m) => !m)}
            aria-label={muted ? t("Unmute") : t("Mute")}
          >
            {muted ? (
              <VolumeX className="size-5" />
            ) : (
              <Volume2 className="size-5" />
            )}
          </button>
          <button
            className="absolute top-3 right-3 rounded-full bg-black/60 p-2"
            onClick={() =>
              navigate({
                to: "/livetv/watch/$channelId",
                params: { channelId: String(current.id) },
              })
            }
            aria-label={t("Watch full screen")}
          >
            <Maximize2 className="size-5" />
          </button>
          <div className="absolute inset-x-0 bottom-0 flex items-center gap-3 bg-gradient-to-t from-black/90 to-transparent px-4 py-3">
            <ChannelLogo channel={current} className="h-8 w-14" />
            <span className="truncate text-sm">
              {previewError ? (
                <span className="text-danger">{previewError}</span>
              ) : (
                <>{t("Now On: {title}", { title: current.now?.title ?? current.name })}</>
              )}
            </span>
          </div>
        </div>
      )}

      {tab === "recordings" ? (
        <Recordings canRecord={!!status.data?.canRecord} />
      ) : channels.isPending ? (
        <Spinner />
      ) : !channels.data?.length ? (
        <p className="text-muted">
          {filter === "favorites"
            ? t("No favourites yet. Tap the heart next to a channel.")
            : filter === "recent"
              ? t("Channels you watch will appear here.")
              : filter === "hidden"
                ? t("No hidden channels. Hide one from a programme's details in the guide.")
                : t("No channels.")}
        </p>
      ) : tab === "guide" ? (
        <Guide
          channels={channels.data}
          filter={filter}
          selected={current?.id}
          onPick={setPreview}
          canRecord={!!status.data?.canRecord}
        />
      ) : (
        <WhatsOn
          channels={channels.data}
          onPick={(id) =>
            navigate({
              to: "/livetv/watch/$channelId",
              params: { channelId: String(id) },
            })
          }
        />
      )}
    </div>
  );
}

function localStorageGet(k: string) {
  try {
    return localStorage.getItem(k);
  } catch {
    return null;
  }
}
function localStorageSet(k: string, v: string) {
  try {
    localStorage.setItem(k, v);
  } catch {
    /* private mode */
  }
}

export function ChannelLogo({
  channel,
  className,
}: {
  channel: LiveChannel;
  className?: string;
}) {
  const [broken, setBroken] = useState(false);
  if (!channel.logoUrl || broken)
    return (
      <div
        className={clsx(
          "grid place-items-center rounded bg-surface-2 text-[10px] font-semibold text-muted",
          className,
        )}
      >
        {channel.number ?? channel.name.slice(0, 4)}
      </div>
    );
  return (
    <img
      src={channel.logoUrl}
      alt=""
      loading="lazy"
      onError={() => setBroken(true)}
      className={clsx("object-contain", className)}
    />
  );
}

function startOfHalfHour(d: Date) {
  const x = new Date(d);
  x.setMinutes(x.getMinutes() < 30 ? 0 : 30, 0, 0);
  return x;
}

function Guide({
  channels,
  filter,
  selected,
  onPick,
  canRecord,
}: {
  channels: LiveChannel[];
  filter: LiveFilter;
  selected?: number;
  onPick: (id: number) => void;
  canRecord: boolean;
}) {
  const now = useClock();
  const [dayOffset, setDayOffset] = useState(0);
  const [shift, setShift] = useState(0); // half-hours from the default start
  const start = startOfHalfHour(now);
  start.setMinutes(start.getMinutes() - 30 + shift * 30);
  if (dayOffset) start.setDate(start.getDate() + dayOffset);
  const end = new Date(start.getTime() + WINDOW_HOURS * 3_600_000);
  const guide = useQuery(liveGuideQuery(filter, start, end));
  const rows = new Map(guide.data?.map((r) => [r.channelId, r.programmes]));
  const fav = useFavorite();
  const hide = useHideChannel();
  const [details, setDetails] = useState<{
    p: LiveProgramme;
    c: LiveChannel;
  } | null>(null);
  const scroller = useRef<HTMLDivElement>(null);
  // The guide scrolls inside its own box (so the time header sticks), at most the height of
  // the visible page; past its ends, scrolling moves the page, so the box can be brought fully
  // into view and its last rows and scrollbar reached.
  const [guideHeight, setGuideHeight] = useState<number>();
  useEffect(() => {
    const main = scroller.current?.closest("main");
    const fit = () => setGuideHeight(Math.max(320, (main?.clientHeight ?? window.innerHeight) - 24));
    fit();
    window.addEventListener("resize", fit);
    return () => window.removeEventListener("resize", fit);
  }, []);
  const x = (t: Date | string) =>
    ((new Date(t).getTime() - start.getTime()) / 60_000) * PX_PER_MIN;
  const width = WINDOW_HOURS * 60 * PX_PER_MIN;
  const ticks = Array.from(
    { length: WINDOW_HOURS * 2 },
    (_, i) => new Date(start.getTime() + i * 1_800_000),
  );
  const nowX = x(now);

  return (
    <div className="space-y-3">
      <div className="flex items-center gap-3">
        <div className="w-36 shrink-0">
          <Select
            value={dayOffset}
            onChange={(e) => (
              setDayOffset(Number(e.target.value)),
              setShift(0)
            )}
            aria-label={t("Day")}
          >
            <option value={0}>{t("Today")}</option>
            <option value={1}>{t("Tomorrow")}</option>
          </Select>
        </div>
        <span className="text-sm text-muted">{timeLabel(start)}</span>
        <div className="ml-auto flex gap-2">
          <button
            className="rounded-full bg-surface-2 p-2 disabled:opacity-40"
            onClick={() => setShift((s) => s - 3)}
            disabled={dayOffset === 0 && shift <= -6}
            aria-label={t("Earlier")}
          >
            <ChevronLeft className="size-4" />
          </button>
          <button
            className="rounded-full bg-surface-2 p-2"
            onClick={() => setShift((s) => s + 3)}
            aria-label={t("Later")}
          >
            <ChevronRight className="size-4" />
          </button>
        </div>
      </div>
      <div
        ref={scroller}
        // Scrolls both ways itself (with a height cap) so the time header can stick to its top.
        className="relative overflow-auto rounded-lg bg-surface"
        style={{ maxHeight: guideHeight ?? "75vh" }}
        role="grid"
        aria-label={t("TV guide")}
      >
        <div style={{ width: CHANNEL_COL + width }} className="relative">
          <div className="sticky top-0 z-10 flex h-9 border-b border-border bg-surface text-xs text-muted">
            <div
              style={{ width: CHANNEL_COL }}
              className="sticky left-0 z-20 shrink-0 bg-surface"
            />
            {ticks.map((t) => (
              <div
                key={t.getTime()}
                style={{ width: 30 * PX_PER_MIN }}
                className="shrink-0 border-l border-border/60 px-2 py-2"
              >
                {timeLabel(t)}
              </div>
            ))}
          </div>
          {channels.map((c) => (
            <div
              key={c.id}
              className="flex border-b border-border/60"
              style={{ height: ROW }}
              role="row"
            >
              <div
                style={{ width: CHANNEL_COL }}
                className={clsx(
                  "sticky left-0 z-10 flex shrink-0 items-center gap-2 bg-surface px-2",
                  c.id === selected && "ring-1 ring-inset ring-accent",
                )}
              >
                <button
                  onClick={() => onPick(c.id)}
                  className={clsx(
                    "flex min-w-0 flex-1 items-center gap-2",
                    c.available === false && "opacity-40",
                  )}
                  aria-label={t("Preview {channel}", { channel: c.name })}
                  title={c.available === false ? c.unavailableReason : undefined}
                >
                  <ChannelLogo channel={c} className="h-9 w-14 shrink-0" />
                  <span className="text-xs text-faint">{c.number}</span>
                </button>
                {c.hidden ? (
                  <button
                    onClick={() => hide.mutate({ id: c.id, hidden: false })}
                    aria-label={t("Show {channel} in the guide", { channel: c.name })}
                    className="p-1"
                  >
                    <Eye className="size-4 text-faint" />
                  </button>
                ) : (
                  <button
                    onClick={() => fav.mutate({ id: c.id, on: !c.favorite })}
                    aria-label={
                      c.favorite
                        ? t("Remove {channel} from favourites", { channel: c.name })
                        : t("Add {channel} to favourites", { channel: c.name })
                    }
                    className="p-1"
                  >
                    <Heart
                      className={clsx(
                        "size-4",
                        c.favorite ? "fill-accent text-accent" : "text-faint",
                      )}
                    />
                  </button>
                )}
              </div>
              <div className="relative shrink-0" style={{ width }}>
                {(rows.get(c.id) ?? []).map((p) => {
                  const left = Math.max(0, x(p.start));
                  const right = Math.min(width, x(p.end));
                  if (right <= left) return null;
                  const onAir =
                    new Date(p.start) <= now && new Date(p.end) > now;
                  return (
                    <button
                      key={p.id}
                      role="gridcell"
                      onClick={() =>
                        onAir && c.id !== selected && c.available !== false
                          ? onPick(c.id)
                          : setDetails({ p, c })
                      }
                      style={{ left: left + 2, width: right - left - 4 }}
                      className={clsx(
                        "absolute top-1.5 bottom-1.5 overflow-hidden rounded-md px-3 py-1.5 text-left",
                        onAir
                          ? "border border-border bg-surface-3 hover:border-accent"
                          : "bg-surface-2 hover:bg-surface-3",
                        onAir && c.available === false && "opacity-50",
                      )}
                    >
                      <div className="flex items-center gap-1.5 truncate text-sm font-medium">
                        {p.recording && (
                          <span
                            className={clsx(
                              "size-2 shrink-0 rounded-full bg-red-500",
                              p.recording === "recording" && "animate-pulse",
                            )}
                            aria-label={
                              p.recording === "recording"
                                ? t("Recording")
                                : t("Will record")
                            }
                          />
                        )}
                        <span className="truncate">{p.title}</span>
                      </div>
                      <div className="truncate text-xs text-muted">
                        {onAir ? t("{minutes}m left", { minutes: minutesLeft(p) }) : timeLabel(p.start)}
                      </div>
                    </button>
                  );
                })}
                {!guide.isPending && !(rows.get(c.id) ?? []).length && (
                  <div className="absolute inset-y-1.5 left-0.5 right-0.5 grid place-items-center rounded-md bg-surface-2/50 text-xs text-faint">
                    {c.name}
                  </div>
                )}
              </div>
            </div>
          ))}
          {nowX > 0 && nowX < width && (
            <div
              className="pointer-events-none absolute top-0 bottom-0 z-10 w-0.5 bg-accent"
              style={{ left: CHANNEL_COL + nowX }}
              aria-hidden
            >
              <div className="absolute -top-0 -left-1.5 size-0 border-x-[7px] border-t-[8px] border-x-transparent border-t-accent" />
            </div>
          )}
        </div>
      </div>
      {details && (
        <div
          className="fixed inset-0 z-50 grid place-items-center bg-black/60 p-4"
          onClick={() => setDetails(null)}
        >
          <div
            className="max-w-md space-y-2 rounded-lg bg-surface p-5"
            onClick={(e) => e.stopPropagation()}
          >
            <div className="flex items-center gap-3">
              <ChannelLogo channel={details.c} className="h-8 w-14" />
              <span className="text-sm text-muted">{details.c.name}</span>
            </div>
            <h2 className="text-lg font-semibold">{details.p.title}</h2>
            <p className="text-sm text-muted">
              {new Date(details.p.start).toLocaleDateString(locale(), {
                weekday: "long",
              })}{" "}
              {timeLabel(details.p.start)}–{timeLabel(details.p.end)}
              {details.p.episode && ` · ${details.p.episode}`}
              {details.p.subtitle && ` · ${details.p.subtitle}`}
            </p>
            {details.p.description && (
              <p className="text-sm">{details.p.description}</p>
            )}
            {details.c.available === false && (
              <p className="text-sm text-muted">
                {details.c.unavailableReason ??
                  t("This channel isn't available right now.")}
              </p>
            )}
            {canRecord && new Date(details.p.end) > now && (
              <RecordButtons
                programme={details.p}
                channel={details.c}
                onDone={() => setDetails(null)}
              />
            )}
            {!details.c.hidden && (
              <button
                className="pt-2 text-sm text-muted hover:text-text"
                onClick={() =>
                  hide.mutate(
                    { id: details.c.id, hidden: true },
                    { onSuccess: () => setDetails(null) },
                  )
                }
              >
                {t("Hide {channel} from the guide", { channel: details.c.name })}
              </button>
            )}
          </div>
        </div>
      )}
    </div>
  );
}

/** The time, updated every 30 seconds. */
function useClock() {
  const [now, setNow] = useState(() => new Date());
  useEffect(() => {
    const t = setInterval(() => setNow(new Date()), 30_000);
    return () => clearInterval(t);
  }, []);
  return now;
}

function WhatsOn({
  channels,
  onPick,
}: {
  channels: LiveChannel[];
  onPick: (id: number) => void;
}) {
  const now = useClock().getTime();
  return (
    <div className="grid grid-cols-[repeat(auto-fill,minmax(240px,1fr))] gap-3">
      {channels.map((c) => {
        const p = c.now;
        const pct = p
          ? Math.min(
              100,
              ((now - new Date(p.start).getTime()) /
                (new Date(p.end).getTime() - new Date(p.start).getTime())) *
                100,
            )
          : 0;
        return (
          <button
            key={c.id}
            onClick={() => onPick(c.id)}
            disabled={c.available === false}
            title={c.available === false ? c.unavailableReason : undefined}
            className="space-y-2 rounded-lg bg-surface p-3 text-left enabled:hover:bg-surface-2 disabled:cursor-not-allowed disabled:opacity-50"
            aria-label={t("Watch {channel}", { channel: c.name })}
          >
            <div className="flex items-center gap-3">
              <ChannelLogo channel={c} className="h-10 w-16" />
              <div className="min-w-0">
                <div className="truncate font-medium">{p?.title ?? c.name}</div>
                <div className="truncate text-xs text-muted">
                  {p
                    ? `${t("{minutes}m left", { minutes: minutesLeft(p) })} · ${c.name}`
                    : c.number
                      ? t("Channel {number}", { number: c.number })
                      : ""}
                </div>
              </div>
            </div>
            {p && (
              <div className="h-1 overflow-hidden rounded-full bg-surface-3">
                <div
                  className="h-full bg-accent"
                  style={{ width: `${pct}%` }}
                />
              </div>
            )}
            {c.available === false ? (
              <div className="text-xs text-muted">
                {c.unavailableReason ?? t("Not available right now")}
              </div>
            ) : (
              c.next && (
                <div className="truncate text-xs text-faint">
                  {t("Next: {title} at {time}", { title: c.next.title, time: timeLabel(c.next.start) })}
                </div>
              )
            )}
          </button>
        );
      })}
    </div>
  );
}

/** Full-screen live TV with channel up/down (LIVE-3). */
export function LiveWatchPage({ channelId }: { channelId: number }) {
  const channels = useQuery(liveChannelsQuery("all"));
  const navigate = useNavigate();
  const list = channels.data ?? [];
  const i = list.findIndex((c) => c.id === channelId);
  const c = list[i];
  const [error, setError] = useState<string | null>(null);
  // Channel up/down skips channels that can't be tuned now (every connection of their
  // source in use); the ones already coming in stay.
  const go = (d: number) => {
    if (!list.length) return;
    let next: LiveChannel | undefined;
    // Not in the list (hidden, or gone): up goes to the last channel, down to the first.
    const from = i >= 0 ? i : d > 0 ? -1 : list.length;
    for (let k = 1; k <= list.length; k++) {
      const cand = list[(from + d * k + list.length * k) % list.length];
      if (cand && (cand.available !== false || cand.id === channelId)) {
        next = cand;
        break;
      }
    }
    if (!next || next.id === channelId) return;
    navigate({
      to: "/livetv/watch/$channelId",
      params: { channelId: String(next.id) },
      replace: true,
    });
  };
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if (ignoreShortcut(e)) return;
      if (e.key === "ArrowUp" || e.key === "PageUp") go(-1);
      if (e.key === "ArrowDown" || e.key === "PageDown") go(1);
      if (e.key === "Escape") navigate({ to: "/livetv" });
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  });
  return (
    <div className="on-black fixed inset-0 z-40 bg-black">
      <LivePlayer
        key={channelId}
        channelId={channelId}
        controls
        className="size-full"
        onError={setError}
      />
      <div className="absolute inset-x-0 top-0 flex items-center gap-3 bg-gradient-to-b from-black/80 to-transparent p-4">
        <Link
          to="/livetv"
          className="rounded-full bg-black/50 p-2"
          aria-label={t("Back to the guide")}
        >
          <ChevronLeft className="size-5" />
        </Link>
        {c && <ChannelLogo channel={c} className="h-9 w-16" />}
        <div className="min-w-0">
          <div className="truncate font-semibold">
            {c?.now?.title ?? c?.name}
          </div>
          <div className="truncate text-xs text-muted">
            {c?.name}
            {c?.now && ` · ${timeLabel(c.now.start)}–${timeLabel(c.now.end)}`}
            {c?.next && ` · ${t("Next: {title}", { title: c.next.title })}`}
          </div>
        </div>
        <div className="ml-auto flex gap-2">
          <button
            className="rounded-full bg-black/50 px-3 py-2 text-sm"
            onClick={() => go(-1)}
            aria-label={t("Channel up")}
          >
            {t("CH ▲")}
          </button>
          <button
            className="rounded-full bg-black/50 px-3 py-2 text-sm"
            onClick={() => go(1)}
            aria-label={t("Channel down")}
          >
            {t("CH ▼")}
          </button>
        </div>
      </div>
      {error && (
        <div className="absolute inset-x-0 bottom-24 text-center text-danger">
          {error}
        </div>
      )}
    </div>
  );
}

/** Record, record the series, or cancel (LIVE-5). */
function RecordButtons({
  programme: p,
  channel: c,
  onDone,
}: {
  programme: LiveProgramme;
  channel: LiveChannel;
  onDone: () => void;
}) {
  const schedule = useSchedule();
  const cancel = useCancelRecording();
  const stop = useStopRecording();
  const recordings = useQuery(recordingsQuery);
  const rec = recordings.data?.find(
    (r) =>
      r.channelId === c.id &&
      new Date(r.start).getTime() === new Date(p.start).getTime() &&
      (r.status === "scheduled" || r.status === "recording"),
  );
  const usage = useQuery(recordingUsageQuery);
  const error = schedule.error ?? cancel.error ?? stop.error;
  if (recordings.isPending) return <Spinner />;
  const theirs = rec && rec.canDelete === false;
  return (
    <div className="space-y-2 pt-2">
      {p.series && (
        <p className="text-xs text-muted">
          {t("A series recording covers this title.")}
        </p>
      )}
      {theirs && (
        <p className="text-xs text-muted">
          {rec.status === "recording"
            ? rec.ownerName
              ? t("Being recorded by {name}.", { name: rec.ownerName })
              : t("Being recorded.")
            : rec.ownerName
              ? t("Will be recorded by {name}.", { name: rec.ownerName })
              : t("Will be recorded.")}
        </p>
      )}
      {!rec && usage.data?.overQuota && (
        <Alert tone="error">
          {t("You're using {usage} of recording space.", { usage: usageLabel(usage.data) })}{" "}
          {usage.data.quotaAction === "deleteOldest"
            ? t("Your oldest watched recordings will be removed to make room; if there aren't enough, new recordings won't be made.")
            : t("Delete some recordings to record more.")}
        </Alert>
      )}
      <div className="flex flex-wrap gap-2">
        {theirs ? null : rec?.status === "recording" ? (
          <StopButtons r={rec} stop={stop} onDone={onDone} />
        ) : rec ? (
          <Button
            variant="ghost"
            loading={cancel.isPending}
            onClick={() => cancel.mutate({ id: rec.id }, { onSuccess: onDone })}
          >
            {t("Don't record")}
          </Button>
        ) : (
          <Button
            variant="primary"
            loading={schedule.isPending && !schedule.variables?.series}
            onClick={() =>
              schedule.mutate(
                { channelId: c.id, start: p.start },
                { onSuccess: onDone },
              )
            }
          >
            {t("Record")}
          </Button>
        )}
        {!p.series && (
          <Button
            variant="ghost"
            loading={schedule.isPending && !!schedule.variables?.series}
            onClick={() =>
              schedule.mutate(
                {
                  channelId: c.id,
                  start: p.start,
                  series: true,
                  anyChannel: true,
                },
                { onSuccess: onDone },
              )
            }
          >
            {t("Record series")}
          </Button>
        )}
      </div>
      {error && <Alert tone="error">{error.message}</Alert>}
    </div>
  );
}

function when(r: Recording) {
  const d = new Date(r.start);
  return `${d.toLocaleDateString(locale(), { weekday: "short", month: "short", day: "numeric" })} ${timeLabel(d)}–${timeLabel(r.end)}`;
}

/** The DVR: in progress, upcoming, series and finished recordings (LIVE-5). */
function Recordings({ canRecord }: { canRecord: boolean }) {
  const me = useQuery(meQuery);
  const ownerKey = `marquee.livetv.recordings.owner.${me.data?.id ?? ""}`;
  const [owner, setOwnerState] = useState<RecordingOwner>("all");
  // Remembered per user; read once the signed-in user is known.
  useEffect(() => {
    if (me.data)
      setOwnerState(localStorageGet(ownerKey) === "me" ? "me" : "all");
  }, [me.data, ownerKey]);
  const setOwner = (o: RecordingOwner) => {
    setOwnerState(o);
    localStorageSet(ownerKey, o);
  };
  const recordings = useQuery(ownRecordingsQuery(owner));
  const rules = useQuery(ownRecordingRulesQuery(owner));
  const usage = useQuery({ ...recordingUsageQuery, enabled: canRecord });
  // Episodes saved for followed series on demand count towards the quota too.
  const follows = useQuery({ ...vodFollowsQuery(), enabled: canRecord, retry: false });
  const followedBytes = (follows.data ?? []).reduce((n, f) => n + f.usedBytes, 0);
  const cancel = useCancelRecording();
  const stop = useStopRecording();
  const stopSeries = useDeleteRule();
  if (recordings.isPending) return <Spinner />;
  const list = recordings.data ?? [];
  const active = list.filter((r) => r.status === "recording");
  const upcoming = list.filter((r) => r.status === "scheduled");
  const done = list.filter(
    (r) => r.status === "completed" || r.status === "failed",
  );
  // A row's Cancel, Delete or Stop series waits for the answer (a second click would fail).
  const cancelling = (id: number) =>
    cancel.isPending && cancel.variables?.id === id;
  const row = (r: Recording, action: React.ReactNode) => (
    <li
      key={r.id}
      className="flex items-center gap-3 rounded-lg bg-surface px-4 py-3"
    >
      {r.status === "recording" && (
        <span className="size-2.5 shrink-0 animate-pulse rounded-full bg-red-500" />
      )}
      <div className="min-w-0 flex-1">
        <div className="truncate font-medium">
          {r.itemId ? (
            <Link
              to="/item/$itemId"
              params={{ itemId: String(r.itemId) }}
              className="hover:underline"
            >
              {r.title}
            </Link>
          ) : (
            r.title
          )}
          {r.series && (
            <span className="ml-2 text-xs font-normal text-muted">{t("Series")}</span>
          )}
        </div>
        <div className="truncate text-sm text-muted">
          {[r.episode, r.subtitle].filter(Boolean).join(" · ")}
          {(r.episode || r.subtitle) && " · "}
          {r.channelName} · {when(r)}
          {r.sizeBytes ? ` · ${formatSize(r.sizeBytes)}` : ""}
          {r.ownerName ? ` · ${t("Recorded by {name}", { name: r.ownerName })}` : ""}
          {r.stoppedEarly ? ` · ${t("Stopped early")}` : ""}
        </div>
        {r.status === "recording" && (
          <div className="text-xs text-muted">{recordingProgress(r)}</div>
        )}
        {r.status === "failed" && (
          <div className="truncate text-sm text-danger">
            {t("Failed: {error}", { error: r.error || t("unknown error") })}
          </div>
        )}
        {r.commercials && r.itemId && (
          <RecordingCommercials itemId={r.itemId} scan={r.commercials} />
        )}
        {r.status === "completed" && r.itemId && <RecordingProgress r={r} />}
      </div>
      {r.status === "completed" && r.itemId && (
        // The player picks up where the caller left off.
        <Link
          to="/play/$itemId"
          params={{ itemId: String(r.itemId) }}
          search={{}}
          className="shrink-0 rounded-md bg-accent px-3 py-1.5 text-sm font-medium text-on-accent hover:bg-accent-strong"
        >
          {(r.viewOffsetMs ?? 0) > 0 ? t("Resume") : t("Play")}
        </Link>
      )}
      {action}
    </li>
  );
  const section = (title: string, items: React.ReactNode[]) =>
    items.length > 0 && (
      <section className="space-y-2">
        <h2 className="text-sm font-semibold tracking-wide text-muted uppercase">
          {title}
        </h2>
        <ul className="space-y-2">{items}</ul>
      </section>
    );
  // Only whoever scheduled a recording or series, or an admin, may cancel or delete it.
  const mine = (x: { canDelete?: boolean }) => x.canDelete !== false;
  const meter = usage.data && (
    <UsageMeter
      used={usage.data.usedBytes}
      quota={usage.data.quotaBytes}
      label={usageLabel(usage.data)}
      over={usage.data.overQuota}
      action={usage.data.quotaAction}
      followed={followedBytes}
    />
  );
  const ownerToggle = (
    <div
      className="inline-flex rounded-lg bg-surface p-0.5 text-sm"
      role="group"
      aria-label={t("Whose recordings")}
    >
      {(
        [
          ["all", t("All recordings")],
          ["me", t("Only mine")],
        ] as const
      ).map(([o, label]) => (
        <button
          key={o}
          type="button"
          aria-pressed={owner === o}
          onClick={() => setOwner(o)}
          className={clsx(
            "rounded-md px-3 py-1",
            owner === o ? "bg-surface-3 text-text" : "text-muted hover:text-text",
          )}
        >
          {label}
        </button>
      ))}
    </div>
  );
  if (!list.length && !rules.data?.length)
    return (
      <div className="space-y-4">
        {meter}
        {ownerToggle}
        <p className="text-muted">
          {owner === "me"
            ? t("You haven't recorded anything yet. Pick a programme in the guide and choose Record.")
            : t("Nothing recorded yet. Pick a programme in the guide and choose Record.")}
        </p>
      </div>
    );
  return (
    <div className="space-y-6">
      {meter}
      {ownerToggle}
      {(cancel.error ?? stop.error ?? stopSeries.error) && (
        <Alert tone="error">
          {(cancel.error ?? stop.error ?? stopSeries.error)?.message}
        </Alert>
      )}
      {section(
        t("Recording now"),
        active.map((r) =>
          row(r, mine(r) && <StopButtons r={r} stop={stop} />),
        ),
      )}
      {section(
        t("Upcoming"),
        upcoming.map((r) =>
          row(
            r,
            mine(r) && (
              <Button
                variant="ghost"
                loading={cancelling(r.id)}
                disabled={cancelling(r.id)}
                onClick={() => cancel.mutate({ id: r.id })}
              >
                {t("Cancel")}
              </Button>
            ),
          ),
        ),
      )}
      {section(
        t("Series"),
        (rules.data ?? []).map((s) => (
          <li
            key={s.id}
            className="flex items-center gap-3 rounded-lg bg-surface px-4 py-3"
          >
            <div className="min-w-0 flex-1">
              <div className="truncate font-medium">{s.title}</div>
              <div className="text-sm text-muted">
                {s.channelName || t("Any channel")} · {tn("{count} upcoming", "{count} upcoming", s.upcoming)}
                {s.ownerName ? ` · ${s.ownerName}` : ""}
              </div>
              {s.paused && (
                <div className="text-sm text-danger">
                  {s.ownerName
                    ? t("Paused: {name} may no longer record", { name: s.ownerName })
                    : t("Paused: its owner may no longer record")}
                </div>
              )}
            </div>
            {mine(s) && (
              <Button
                variant="ghost"
                loading={stopSeries.isPending && stopSeries.variables === s.id}
                disabled={stopSeries.isPending && stopSeries.variables === s.id}
                onClick={() => stopSeries.mutate(s.id)}
              >
                {t("Stop series")}
              </Button>
            )}
          </li>
        )),
      )}
      {section(
        t("Recorded"),
        done.map((r) =>
          row(
            r,
            mine(r) && (
              <Button
                variant="ghost"
                loading={cancelling(r.id)}
                disabled={cancelling(r.id)}
                onClick={() => {
                  if (
                    r.status === "failed" ||
                    window.confirm(t("Delete the recording of {title}?", { title: r.title }))
                  )
                    cancel.mutate({
                      id: r.id,
                      deleteFile: r.status !== "failed",
                    });
                }}
              >
                {r.status === "failed" ? t("Dismiss") : t("Delete")}
              </Button>
            ),
          ),
        ),
      )}
    </div>
  );
}

/** Stop and keep / Stop and delete for a recording in progress (owner or admin). */
function StopButtons({
  r,
  stop,
  onDone,
}: {
  r: Recording;
  stop: ReturnType<typeof useStopRecording>;
  onDone?: () => void;
}) {
  const busy = stop.isPending && stop.variables?.id === r.id;
  return (
    <div className="flex shrink-0 flex-wrap gap-2">
      <Button
        size="sm"
        variant="ghost"
        loading={busy && stop.variables?.keep}
        disabled={busy}
        onClick={() =>
          stop.mutate({ id: r.id, keep: true }, { onSuccess: onDone })
        }
      >
        {t("Stop and keep")}
      </Button>
      <Button
        size="sm"
        variant="danger"
        loading={busy && !stop.variables?.keep}
        disabled={busy}
        onClick={() =>
          window.confirm(stopDeleteConfirm(r.title)) &&
          stop.mutate({ id: r.id, keep: false }, { onSuccess: onDone })
        }
      >
        {t("Stop and delete")}
      </Button>
    </div>
  );
}

/** Recordings in progress, at the top of every Live TV tab: channel, title, time in and
 * left, and Stop and keep / Stop and delete for whoever may (LIVE-5). */
function RecordingNow() {
  const recordings = useQuery(recordingsQuery);
  const stop = useStopRecording();
  const [, tick] = useState(0);
  useEffect(() => {
    const t = setInterval(() => tick((n) => n + 1), 30_000);
    return () => clearInterval(t);
  }, []);
  const active = (recordings.data ?? []).filter((r) => r.status === "recording");
  if (!active.length) return null;
  return (
    <section
      aria-label={t("Recording now")}
      className="space-y-2 rounded-lg border border-red-500/40 bg-surface px-4 py-3"
    >
      <h2 className="flex items-center gap-2 text-sm font-semibold">
        <span className="size-2.5 animate-pulse rounded-full bg-red-500" aria-hidden />
        {t("Recording now")}
      </h2>
      <ul className="divide-y divide-border">
        {active.map((r) => (
          <li key={r.id} className="flex flex-wrap items-center gap-3 py-2">
            <div className="min-w-0 flex-1">
              <div className="truncate font-medium">{r.title}</div>
              <div className="truncate text-xs text-muted">
                {r.channelName} · {recordingProgress(r)}
                {r.ownerName ? ` · ${r.ownerName}` : ""}
              </div>
            </div>
            {r.canDelete !== false && <StopButtons r={r} stop={stop} />}
          </li>
        ))}
      </ul>
      {stop.error && <Alert tone="error">{stop.error.message}</Alert>}
    </section>
  );
}

/** A finished recording's progress: a bar while part-watched, or "Watched". */
function RecordingProgress({ r }: { r: Recording }) {
  const offset = r.viewOffsetMs ?? 0;
  const total = r.durationMs ?? 0;
  if (offset > 0 && total > 0) {
    const pct = Math.min(100, (offset / total) * 100);
    return (
      <div className="mt-1.5 flex max-w-sm items-center gap-2 text-xs text-muted">
        <div
          className="h-1 flex-1 overflow-hidden rounded-full bg-surface-3"
          role="progressbar"
          aria-label={t("Watched so far")}
          aria-valuemin={0}
          aria-valuemax={100}
          aria-valuenow={Math.round(pct)}
        >
          <div className="h-full rounded-full bg-accent" style={{ width: `${pct}%` }} />
        </div>
        <span>
          {t("{done} of {total}", { done: formatTrackTime(offset), total: formatTrackTime(total) })}
        </span>
      </div>
    );
  }
  if (r.watched) return <div className="mt-0.5 text-xs text-muted">{t("Watched")}</div>;
  return null;
}

/** The signed-in person's recording space: "12.4 of 50 GB", with a bar when there's a quota. */
function UsageMeter({
  used,
  quota,
  label,
  over,
  action,
  followed = 0,
}: {
  used: number;
  quota: number;
  label: string;
  over: boolean;
  action?: string;
  /** Of used, episodes saved for followed series. */
  followed?: number;
}) {
  const pct = quota > 0 ? Math.min(100, (used / quota) * 100) : 0;
  return (
    <div className="max-w-md space-y-1.5">
      <div className="flex items-baseline justify-between gap-3 text-sm">
        <span className="text-muted">{followed > 0 ? t("Your recordings and followed series") : t("Your recordings")}</span>
        <span className={clsx(over ? "text-danger" : "text-text")}>
          {label}
        </span>
      </div>
      {quota > 0 && (
        <div
          className="h-1.5 overflow-hidden rounded-full bg-surface-2"
          role="meter"
          aria-label={t("Recording space used")}
          aria-valuemin={0}
          aria-valuemax={quota}
          aria-valuenow={Math.min(used, quota)}
        >
          <div
            className={clsx(
              "h-full rounded-full",
              over ? "bg-danger" : pct > 85 ? "bg-warning" : "bg-accent",
            )}
            style={{ width: `${pct}%` }}
          />
        </div>
      )}
      {followed > 0 && (
        <p className="text-xs text-muted">
          {t("Includes {size} of episodes saved for series you follow on demand.", { size: formatSize(followed) })}
        </p>
      )}
      {over && (
        <p className="text-sm text-danger">
          {t("You're over your recording quota.")}{" "}
          {action === "deleteOldest"
            ? t("Your oldest watched recordings are removed to make room for new ones; if there aren't enough, new recordings aren't made.")
            : t("New recordings won't be made until you delete some.")}
        </p>
      )}
    </div>
  );
}

/** Admins: a finished recording's commercials, with Remove now and Restore original. */
function RecordingCommercials({
  itemId,
  scan,
}: {
  itemId: number;
  scan: CommercialScan;
}) {
  // The latest answer to Remove or Restore shows until the list brings a newer scan.
  const [answer, setAnswer] = useState<{ c: CommercialScan; scan: CommercialScan }>();
  const keep = (c: CommercialScan) => setAnswer({ c, scan });
  const remove = useRemoveCommercials(itemId, keep);
  const restore = useRestoreCommercials(itemId, keep);
  const c = answer && answer.scan === scan ? answer.c : scan;
  const error = remove.error ?? restore.error;
  return (
    <div className="mt-0.5 flex flex-wrap items-center gap-x-3 text-xs text-muted">
      <span className={clsx(c.status === "failed" && "text-danger")}>
        {commercialsText(c)}
      </span>
      {canRemove(c) && (
        <button
          className="text-accent hover:underline disabled:opacity-50"
          disabled={remove.isPending}
          onClick={() => window.confirm(t(removeConfirm)) && remove.mutate()}
        >
          {t("Remove commercials now")}
        </button>
      )}
      {c.canRestore && (
        <button
          className="text-accent hover:underline disabled:opacity-50"
          disabled={restore.isPending}
          onClick={() => window.confirm(t(restoreConfirm)) && restore.mutate()}
        >
          {t("Restore original")}
        </button>
      )}
      {error && <span className="text-danger">{error.message}</span>}
    </div>
  );
}
