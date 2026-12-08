import { useQuery } from "@tanstack/react-query";
import { Link } from "@tanstack/react-router";
import { useState } from "react";
import { api, unwrap } from "@/api/client";
import { usersQuery } from "@/api/queries";
import type { components } from "@/api/schema.gen";
import { locale, t, tk, tn, tr } from "@/i18n";
import { chartSpan } from "./statsSpan";
import { Alert, Card, Select, Spinner } from "@/components/ui";

type Stats = components["schemas"]["Stats"];
type Count = components["schemas"]["StatsCount"];
type PlaylistStats = components["schemas"]["PlaylistStats"];
type HomeRowStats = components["schemas"]["HomeRowStats"];

const periods = [
  { days: 7, label: tk("Last 7 days") },
  { days: 30, label: tk("Last 30 days") },
  { days: 90, label: tk("Last 90 days") },
  { days: 365, label: tk("Last year") },
  { days: 0, label: tk("All time") },
];

const hrs = (h: number) =>
  h >= 100
    ? t("{hours} h", { hours: Math.round(h) })
    : h >= 1
      ? t("{hours} h", { hours: h.toLocaleString(locale(), { minimumFractionDigits: 1, maximumFractionDigits: 1 }) })
      : t("{minutes} min", { minutes: Math.round(h * 60) });

/** Playback statistics (ADM-4): everyone for admins (with a person filter), or your own. */
export function StatsView({ admin }: { admin: boolean }) {
  const [days, setDays] = useState(30);
  const [user, setUser] = useState<number | undefined>();
  const users = useQuery({ ...usersQuery, enabled: admin });
  const stats = useQuery({
    queryKey: ["stats", days, user],
    queryFn: () => unwrap(api.GET("/stats", { params: { query: { days, userId: user, limit: 10 } } })),
  });
  const s = stats.data;
  return (
    <div className="space-y-6">
      <div className="flex flex-wrap gap-3">
        <div className="w-44">
          <Select aria-label={t("Period")} value={days} onChange={(e) => setDays(Number(e.target.value))}>
            {periods.map((p) => (
              <option key={p.days} value={p.days}>
                {t(p.label)}
              </option>
            ))}
          </Select>
        </div>
        {admin && (
          <div className="w-52">
            <Select aria-label={t("Person")} value={user ?? ""} onChange={(e) => setUser(e.target.value ? Number(e.target.value) : undefined)}>
              <option value="">{t("Everyone")}</option>
              {users.data?.map((u) => (
                <option key={u.id} value={u.id}>
                  {u.displayName}
                </option>
              ))}
            </Select>
          </div>
        )}
      </div>
      {stats.isError && <Alert tone="error">{stats.error.message}</Alert>}
      {stats.isPending && <Spinner />}
      {s && s.plays === 0 && <p className="text-muted">{t("Nothing played in this period.")}</p>}
      {s && s.plays > 0 && (
        <>
          <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
            <Tile label={t("Plays")} value={s.plays.toLocaleString(locale())} />
            <Tile label={t("Watched")} value={hrs(s.videoHours)} />
            <Tile label={t("Listened")} value={hrs(s.musicHours)} />
            {admin && !user ? <Tile label={t("People")} value={String(s.users)} /> : <Tile label={t("Per day")} value={hrs(s.hours / Math.max(1, s.days.length))} />}
          </div>
          <Card title={t("Plays per day")}>
            <DailyChart days={s.days} period={days} />
          </Card>
          <div className="grid gap-6 lg:grid-cols-2">
            <TopList title={t("Movies")} items={s.movies} link />
            <TopList title={t("Shows")} items={s.shows} link />
            <TopList title={t("Artists")} items={s.artists} link />
            <TopList title={t("Albums")} items={s.albums} link />
            <TopList title={t("Tracks")} items={s.tracks} link />
            {admin && !user && <TopList title={t("People")} items={s.people} />}
            <TopList title={t("Apps")} items={s.platforms.map((p) => ({ ...p, title: platformName(p.title) }))} />
            <Delivery s={s} />
          </div>
          {!!s.homeRows?.length && <HomeRows rows={s.homeRows} />}
          {!!s.playlists?.length && <Playlists rows={s.playlists} />}
        </>
      )}
    </div>
  );
}

function platformName(p: string) {
  return ({ web: t("Web"), ios: "iPhone", ipados: "iPad", tvos: "Apple TV", android: "Android", plex: t("Plex (imported)"), marquee: t("Other") } as Record<string, string>)[p] ?? p;
}

function Tile({ label, value }: { label: string; value: string }) {
  return (
    <div className="rounded-lg border border-border bg-surface px-4 py-3">
      <div className="text-xs text-muted uppercase hyphens-auto break-words">{label}</div>
      <div className="mt-1 text-2xl font-semibold tabular-nums">{value}</div>
    </div>
  );
}

/** Stacked daily bars: video and music plays. Days with nothing played are filled in. */
function DailyChart({ days, period }: { days: Stats["days"]; period: number }) {
  const byDate = new Map(days.map((d) => [d.date, d]));
  const span = chartSpan(period, days.map((d) => d.date));
  const list: { date: string; video: number; music: number }[] = [];
  const end = new Date();
  for (let i = span - 1; i >= 0; i--) {
    const d = new Date(end);
    d.setDate(end.getDate() - i);
    const key = `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
    const v = byDate.get(key);
    list.push({ date: key, video: v?.video ?? 0, music: v?.music ?? 0 });
  }
  const max = Math.max(1, ...list.map((d) => d.video + d.music));
  return (
    <figure>
      <div className="flex h-36 items-end gap-px" role="img" aria-label={tn("Plays per day over {count} day, at most {max} in a day", "Plays per day over {count} days, at most {max} in a day", span, { max })}>
        {list.map((d) => (
          <div key={d.date} className="flex h-full min-w-0 flex-1 flex-col justify-end" title={t("{date}: {video} video, {music} music", { date: d.date, video: d.video, music: d.music })}>
            <div className="bg-chart-1/70" style={{ height: `${(d.music / max) * 100}%` }} />
            <div className="bg-accent/80" style={{ height: `${(d.video / max) * 100}%` }} />
          </div>
        ))}
      </div>
      <figcaption className="mt-2 flex gap-5 text-xs text-muted">
        <span className="flex items-center gap-1.5">
          <span className="size-2.5 rounded-sm bg-accent/80" /> {t("Video")}
        </span>
        <span className="flex items-center gap-1.5">
          <span className="size-2.5 rounded-sm bg-chart-1/70" /> {t("Music")}
        </span>
        <span className="ml-auto">{tn("busiest day: {count} play", "busiest day: {count} plays", max)}</span>
      </figcaption>
    </figure>
  );
}

function TopList({ title, items, link }: { title: string; items: Count[]; link?: boolean }) {
  if (!items.length) return null;
  const max = items[0]!.plays;
  return (
    <Card title={title}>
      <ol className="-my-2 space-y-1">
        {items.map((c, i) => (
          <li key={`${c.id ?? c.title}-${i}`} className="relative flex items-center gap-3 overflow-hidden rounded px-2 py-1.5">
            <div className="absolute inset-y-0 left-0 rounded bg-surface-2" style={{ width: `${(c.plays / max) * 100}%` }} aria-hidden />
            <span className="relative w-5 text-right text-xs text-faint tabular-nums">{i + 1}</span>
            <span className="relative min-w-0 flex-1">
              {link && c.id ? (
                <Link to="/item/$itemId" params={{ itemId: String(c.id) }} className="block truncate text-sm font-medium hover:underline">
                  {c.title}
                </Link>
              ) : (
                <span className="block truncate text-sm font-medium">{c.title}</span>
              )}
              {c.subtitle && <span className="block truncate text-xs text-muted">{c.subtitle}</span>}
            </span>
            <span className="relative text-right text-xs text-muted tabular-nums">
              {tn("{count} play", "{count} plays", c.plays)}
              <br />
              {hrs(c.hours)}
            </span>
          </li>
        ))}
      </ol>
    </Card>
  );
}

function Delivery({ s }: { s: Stats }) {
  const b = (v: string) => <span className="font-medium text-text tabular-nums">{v}</span>;
  const rows = [
    { key: "directPlay", n: s.methods.directPlay, cls: "bg-success/70", text: (percent: number) => tr("<b>{percent}%</b> direct play", { b, percent }) },
    { key: "directStream", n: s.methods.directStream, cls: "bg-chart-1/70", text: (percent: number) => tr("<b>{percent}%</b> direct stream", { b, percent }) },
    { key: "transcode", n: s.methods.transcode, cls: "bg-accent/80", text: (percent: number) => tr("<b>{percent}%</b> transcode", { b, percent }) },
  ];
  const total = Math.max(1, rows.reduce((a, r) => a + r.n, 0));
  const net = Math.max(1, s.local + s.remote);
  return (
    <Card title={t("How it played")}>
      <div className="space-y-3">
        <div className="flex h-3 overflow-hidden rounded-full bg-surface-2" role="img" aria-label={t("Delivery method")}>
          {rows.map((r) => (
            <div key={r.key} className={r.cls} style={{ width: `${(r.n / total) * 100}%` }} />
          ))}
        </div>
        <ul className="flex flex-wrap gap-x-4 gap-y-1 text-xs text-muted">
          {rows.map((r) => (
            <li key={r.key}>{r.text(Math.round((r.n / total) * 100))}</li>
          ))}
        </ul>
        <p className="text-sm text-muted">
          {t("{home}% at home, {away}% away (over Tailscale).", { home: Math.round((s.local / net) * 100), away: Math.round((s.remote / net) * 100) })}
        </p>
      </div>
    </Card>
  );
}

/** How the music from each kind of station and mix went (MUSIC-17): a high skip rate shows a
 * kind that misses. */
function Playlists({ rows }: { rows: PlaylistStats[] }) {
  const pct = (v: number) => `${Math.round(v * 100)}%`;
  return (
    <Card
      title={t("Music playlists")}
      description={t("Plays from each kind of radio and mix: how many were listened to the end, how many were skipped in the first 30 seconds, and the tracks favourited within a week of playing from it.")}
    >
      <div className="overflow-x-auto">
        <table className="w-full min-w-[32rem] text-left text-sm">
          <thead className="text-xs text-muted">
            <tr>
              <th className="py-1.5 font-medium">{t("From")}</th>
              <th className="py-1.5 text-right font-medium">{t("Plays")}</th>
              <th className="py-1.5 text-right font-medium">{t("To the end")}</th>
              <th className="py-1.5 text-right font-medium">{t("Skipped")}</th>
              <th className="py-1.5 text-right font-medium">{t("Favourited")}</th>
            </tr>
          </thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.context} className="border-t border-border">
                <td className="py-1.5">{r.label}</td>
                <td className="py-1.5 text-right tabular-nums">{r.plays.toLocaleString(locale())}</td>
                <td className="py-1.5 text-right tabular-nums">{pct(r.finished)}</td>
                <td className="py-1.5 text-right tabular-nums">{pct(r.skipped)}</td>
                <td className="py-1.5 text-right tabular-nums">{r.favourited.toLocaleString(locale())}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </Card>
  );
}

/** How each kind of Home row did for movies and shows (USER-16): rows that show plenty and
 * get few plays are the ones missing. */
function HomeRows({ rows }: { rows: HomeRowStats[] }) {
  const pct = (v: number) => `${Math.round(v * 100)}%`;
  return (
    <Card
      title={t("Home rows")}
      description={t("Movies and shows played from each kind of Home row: a play counts for the row that showed the title in the two days before. Shown is how many titles it put in front of people.")}
    >
      <div className="overflow-x-auto">
        <table className="w-full min-w-[32rem] text-left text-sm">
          <thead className="text-xs text-muted">
            <tr>
              <th className="py-1.5 font-medium">{t("Row")}</th>
              <th className="py-1.5 text-right font-medium">{t("Shown")}</th>
              <th className="py-1.5 text-right font-medium">{t("Plays")}</th>
              <th className="py-1.5 text-right font-medium">{t("Viewers")}</th>
              <th className="py-1.5 text-right font-medium">{t("To the end")}</th>
            </tr>
          </thead>
          <tbody>
            {rows.map((r) => (
              <tr key={r.row} className="border-t border-border">
                <td className="py-1.5">{r.label}</td>
                <td className="py-1.5 text-right tabular-nums">{r.shown.toLocaleString(locale())}</td>
                <td className="py-1.5 text-right tabular-nums">{r.plays.toLocaleString(locale())}</td>
                <td className="py-1.5 text-right tabular-nums">{r.viewers.toLocaleString(locale())}</td>
                <td className="py-1.5 text-right tabular-nums">{r.plays ? pct(r.finished) : "–"}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </Card>
  );
}
