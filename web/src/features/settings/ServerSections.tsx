import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Gauge, RefreshCw } from "lucide-react";
import { useState } from "react";
import { api, unwrap } from "@/api/client";
import { systemInfoQuery, useUpdateSettings } from "@/api/queries";
import type { ServerSettings, ServerSettingsUpdate } from "@/api/types";
import { Alert, Button, Card, Field, Input, Select, Spinner, StringListEditor, Toggle } from "@/components/ui";
import { locale, t, tk, tr } from "@/i18n";
import { SaveBar } from "./SaveBar";
import { RestartServer } from "./TasksSettings";
import { useSectionDraft } from "./useSectionDraft";

export const languages = [
  ["en-US", tk("English (US)")],
  ["en-GB", tk("English (UK)")],
  ["ja-JP", tk("Japanese")],
  ["es-ES", tk("Spanish")],
  ["fr-FR", tk("French")],
  ["de-DE", tk("German")],
  ["it-IT", tk("Italian")],
  ["pt-BR", tk("Portuguese (Brazil)")],
  ["ko-KR", tk("Korean")],
  ["zh-CN", tk("Chinese (Simplified)")],
] as const;

/** Number input that edits a kbps value in Mbps. Empty or 0 means "not set / unlimited". */
export function MbpsInput({ id, kbps, onChange, placeholder }: { id: string; kbps: number | undefined; onChange: (kbps: number) => void; placeholder?: string }) {
  return (
    <div className="relative">
      <Input
        id={id}
        type="number"
        min={0}
        step={0.1}
        inputMode="decimal"
        placeholder={placeholder}
        value={kbps ? kbps / 1000 : ""}
        onChange={(e) => onChange(Math.round((parseFloat(e.target.value) || 0) * 1000))}
        className="pr-14"
      />
      <span className="pointer-events-none absolute top-1/2 right-3 -translate-y-1/2 text-sm text-faint">Mbps</span>
    </div>
  );
}

export function GeneralSettings() {
  const s = useSectionDraft("general");
  if (!s.draft) return <Spinner />;
  return (
    <>
      <Card>
        <Field label={t("Server name")} help={t("Shown in every Marquee app.")}>
          {(id) => <Input id={id} maxLength={64} value={s.draft!.serverName ?? ""} onChange={(e) => s.update({ serverName: e.target.value })} />}
        </Field>
        <Field label={t("Default metadata language")} help={t("Titles, summaries and artwork are fetched in this language. Libraries can override it.")}>
          {(id) => (
            <Select id={id} value={s.draft!.metadataLanguage} onChange={(e) => s.update({ metadataLanguage: e.target.value })}>
              {languages.map(([v, l]) => (
                <option key={v} value={v}>
                  {t(l)}
                </option>
              ))}
            </Select>
          )}
        </Field>
        <Toggle
          label={t("Ask people to rate movies and episodes when they finish them")}
          help={t("A small card with stars when a movie or episode ends. Each person can turn it off for themselves.")}
          checked={!!s.draft.ratingPrompt}
          onChange={(v) => s.update({ ratingPrompt: v })}
        />
        <Toggle
          label="Muse"
          help={t("Lets people describe the music, movies and shows they want in words. Turning it off hides Muse in the web app and every other app on this server. Radios, mixes and recommendations keep working.")}
          checked={!!s.draft.muse}
          onChange={(v) => s.update({ muse: v })}
        />
      </Card>
      <div className="mt-6">
        <Updates enabled={!!s.draft.checkForUpdates} onEnabled={(v) => s.update({ checkForUpdates: v })} />
      </div>
      <div className="mt-6">
        <RestartServer />
      </div>
      <SaveBar dirty={s.dirty} saving={s.saving} error={s.error} savedAt={s.savedAt} onSave={s.save} onReset={s.reset} />
    </>
  );
}

const updateKey = ["system", "update"];

/** Whether a newer Marquee release is out (ADM-5); the switch is part of the General draft. */
function Updates({ enabled, onEnabled }: { enabled: boolean; onEnabled: (v: boolean) => void }) {
  const qc = useQueryClient();
  const status = useQuery({ queryKey: updateKey, queryFn: () => unwrap(api.GET("/system/update")) });
  const check = useMutation({
    mutationFn: () => unwrap(api.POST("/system/update/check")),
    onSuccess: (d) => {
      qc.setQueryData(updateKey, d);
      void qc.invalidateQueries({ queryKey: ["notifications"] });
    },
  });
  const u = status.data;
  return (
    <Card
      title={t("Updates")}
      description={t("Marquee asks GitHub once a day whether a newer release is out, and tells administrators under the bell until they close the notice. It doesn't install anything: update the container the way you installed it (Unraid, Docker Compose, …).")}
    >
      <Toggle label={t("Check for updates")} checked={enabled} onChange={onEnabled} />
      {u && (
        <div className="space-y-2 text-sm">
          {u.updateAvailable && u.latestVersion ? (
            <Alert tone="info">
              {t("Marquee {latest} is available. This server runs {current}.", { latest: u.latestVersion, current: u.currentVersion })}{" "}
              {u.releaseUrl && (
                <a className="underline" href={u.releaseUrl} target="_blank" rel="noreferrer">
                  {t("What's new")}
                </a>
              )}
            </Alert>
          ) : (
            <p className="text-muted">
              {!u.latestVersion
                ? t("This server runs Marquee {current}.", { current: u.currentVersion })
                : u.latestVersion === u.currentVersion
                  ? t("Marquee {current} is the latest release.", { current: u.currentVersion })
                  : t("This server runs Marquee {current}; the latest release is {latest}.", { current: u.currentVersion, latest: u.latestVersion })}
            </p>
          )}
          {u.error && <Alert tone="error">{t("The last check failed: {error}", { error: u.error })}</Alert>}
          <p className="text-faint">{u.checkedAt ? t("Last checked {date}", { date: new Date(u.checkedAt).toLocaleString(locale()) }) : t("Not checked yet")}</p>
        </div>
      )}
      <div>
        <Button onClick={() => check.mutate()} loading={check.isPending}>
          <RefreshCw className="size-4" /> {t("Check now")}
        </Button>
      </div>
    </Card>
  );
}

export function NetworkSettings() {
  const s = useSectionDraft("network");
  const info = useQuery(systemInfoQuery);
  if (!s.draft) return <Spinner />;
  return (
    <>
      <div className="space-y-6">
        {info.data && (
          <Alert tone="info">
            {info.data.networkClass === "local"
              ? tr("This browser is connected as <b>Local</b>.", { b: (x) => <strong className="text-text">{x}</strong> })
              : tr("This browser is connected as <b>Remote</b>.", { b: (x) => <strong className="text-text">{x}</strong> })}
          </Alert>
        )}
        <Card title={t("Local network")} description={t("Devices on these networks connect directly and always get full quality. Everything else, including Tailscale, is treated as remote.")}>
          <Field label={t("LAN subnets")} help={t("CIDR notation, e.g. 192.168.1.0/24. Tailscale addresses (100.64.0.0/10) are always remote.")}>
            {() => <StringListEditor values={s.draft!.lanSubnets ?? []} onChange={(v) => s.update({ lanSubnets: v })} placeholder="192.168.1.0/24" addLabel={t("Add subnet")} />}
          </Field>
          <Field label={t("Local server address")} help={t("The address local apps use, e.g. http://192.168.1.20:32500.")}>
            {(id) => <Input id={id} placeholder="http://192.168.1.20:32500" value={s.draft!.lanUrl ?? ""} onChange={(e) => s.update({ lanUrl: e.target.value })} />}
          </Field>
          <Toggle
            label={t("Advertise on the local network (Bonjour)")}
            help={t("Lets iPhone, iPad and Apple TV apps find this server automatically.")}
            checked={!!s.draft.bonjourEnabled}
            onChange={(v) => s.update({ bonjourEnabled: v })}
          />
        </Card>
      </div>
      <SaveBar dirty={s.dirty} saving={s.saving} error={s.error} savedAt={s.savedAt} onSave={s.save} onReset={s.reset} />
    </>
  );
}

export function RemoteAccessSettings() {
  const s = useSectionDraft("remoteAccess");
  if (!s.draft) return <Spinner />;
  const d = s.draft;
  return (
    <>
      <div className="space-y-6">
        <Card title="Tailscale" description={t("Remote devices reach this server through your tailnet. Local devices never use Tailscale.")}>
          <Toggle label={t("Allow remote streaming")} checked={!!d.enabled} onChange={(v) => s.update({ enabled: v })} />
          <Field
            label={t("Remote server address")}
            help={tr("The HTTPS address from <code>{command}</code>, e.g. https://tower.your-tailnet.ts.net.", { code: (x) => <code className="text-text">{x}</code>, command: "tailscale serve" })}
          >
            {(id) => <Input id={id} placeholder="https://tower.your-tailnet.ts.net" value={d.remoteUrl ?? ""} onChange={(e) => s.update({ remoteUrl: e.target.value })} />}
          </Field>
        </Card>
        <Card
          title={t("Bandwidth")}
          description={t("Remote quality is chosen automatically: the lowest of the app’s quality setting, the user’s limit, the measured connection speed, and this server’s fair share of upload bandwidth.")}
        >
          <Field label={t("Internet upload speed")} help={t("Your server’s upload speed. Shared fairly between remote streams. Leave empty if unknown.")}>
            {(id) => <MbpsInput id={id} kbps={d.uploadSpeedKbps} onChange={(v) => s.update({ uploadSpeedKbps: v })} placeholder={t("e.g. {example}", { example: 40 })} />}
          </Field>
          <SpeedTest draft={d} onUse={(kbps) => s.update({ uploadSpeedKbps: kbps })} />
          <div className="grid gap-5 sm:grid-cols-2">
            <Field label={t("Total remote limit")} help={t("Across all remote streams. Empty = no limit.")}>
              {(id) => <MbpsInput id={id} kbps={d.totalRemoteLimitKbps} onChange={(v) => s.update({ totalRemoteLimitKbps: v })} placeholder={t("Unlimited")} />}
            </Field>
            <Field label={t("Per-stream remote limit")} help={t("Empty = no limit.")}>
              {(id) => <MbpsInput id={id} kbps={d.perStreamRemoteLimitKbps} onChange={(v) => s.update({ perStreamRemoteLimitKbps: v })} placeholder={t("Unlimited")} />}
            </Field>
          </div>
          <Field label={t("Minimum per-stream bandwidth")} help={t("Floor when many remote streams share the upload. Below this, new streams start at the lowest quality.")}>
            {(id) => <MbpsInput id={id} kbps={d.minStreamKbps} onChange={(v) => s.update({ minStreamKbps: v })} />}
          </Field>
        </Card>
      </div>
      <SaveBar dirty={s.dirty} saving={s.saving} error={s.error} savedAt={s.savedAt} onSave={s.save} onReset={s.reset} />
    </>
  );
}

export function SecretField({ label, help, isSet, value, onChange, placeholder = t("Paste API key") }: { label: string; help: React.ReactNode; isSet: boolean; value: string | undefined; onChange: (v: string | undefined) => void; placeholder?: string }) {
  const [editing, setEditing] = useState(false);
  // After a save (the draft's value cleared) or a change on the server, show the state again.
  const [seen, setSeen] = useState({ isSet, value });
  if (seen.isSet !== isSet || (seen.value !== undefined && value === undefined)) {
    setSeen({ isSet, value });
    setEditing(false);
  } else if (seen.value !== value) setSeen({ isSet, value });
  return (
    <Field label={label} help={help}>
      {(id) =>
        editing || !isSet ? (
          // An emptied field leaves the saved secret alone (Remove is for removing it).
          // Emptying it while typing isn't a save: it stays a field (until it's left empty).
          <Input
            id={id}
            type="password"
            autoComplete="off"
            placeholder={placeholder}
            value={value ?? ""}
            onChange={(e) => {
              const next = e.target.value || undefined;
              if (next === undefined) setSeen({ isSet, value: undefined });
              onChange(next);
            }}
            onBlur={() => value === undefined && setEditing(false)}
          />
        ) : (
          <div className="flex items-center gap-3">
            {value === "" ? (
              <span className="rounded bg-danger/15 px-2 py-1 text-xs font-medium text-danger">{t("Removed when you save")}</span>
            ) : (
              <span className="rounded bg-success/15 px-2 py-1 text-xs font-medium text-success">{t("Configured")}</span>
            )}
            <Button size="sm" variant="ghost" onClick={() => setEditing(true)}>
              {t("Replace")}
            </Button>
            <Button size="sm" variant="ghost" onClick={() => onChange("")}>
              {t("Remove")}
            </Button>
          </div>
        )
      }
    </Field>
  );
}

export function MetadataSettings() {
  // Secrets are write-only: the server returns *Set flags; the draft carries new values to send.
  const s = useSectionDraft("metadata", (d) => {
    const x = d as typeof d & { tmdbApiKey?: string; fanartApiKey?: string; openSubtitlesApiKey?: string; omdbApiKey?: string; openSubtitlesPassword?: string };
    return {
      tmdbApiKey: x.tmdbApiKey,
      fanartApiKey: x.fanartApiKey,
      openSubtitlesApiKey: x.openSubtitlesApiKey,
      openSubtitlesUsername: d.openSubtitlesUsername,
      openSubtitlesPassword: x.openSubtitlesPassword,
      omdbApiKey: x.omdbApiKey,
      omdbDailyLimit: d.omdbDailyLimit,
      animeEpisodeOrdering: d.animeEpisodeOrdering,
    };
  });
  if (!s.draft) return <Spinner />;
  const d = s.draft as typeof s.draft & { tmdbApiKey?: string; fanartApiKey?: string; openSubtitlesApiKey?: string; omdbApiKey?: string; openSubtitlesPassword?: string };
  const set = (k: "tmdbApiKey" | "fanartApiKey" | "openSubtitlesApiKey" | "omdbApiKey" | "openSubtitlesPassword") => (v: string | undefined) => s.update({ [k]: v } as Partial<typeof d>);
  return (
    <>
      <div className="space-y-6">
        <Card title={t("Providers")} description={t("Movies, TV and anime use TMDB, with AniList for anime. Music uses MusicBrainz (no key needed).")}>
          <SecretField label={t("TMDB API key")} help={t("Free at themoviedb.org → Settings → API. Required for movie and TV metadata.")} isSet={!!d.tmdbApiKeySet} value={d.tmdbApiKey} onChange={set("tmdbApiKey")} />
          <SecretField label={t("Fanart.tv API key")} help={t("Optional. Adds logos, clear art and artist images.")} isSet={!!d.fanartApiKeySet} value={d.fanartApiKey} onChange={set("fanartApiKey")} />
          <SecretField
            label={t("OpenSubtitles API key")}
            help={t("Optional. Enables “Find subtitles” in the player. Get one at opensubtitles.com → API consumers.")}
            isSet={!!d.openSubtitlesApiKeySet}
            value={d.openSubtitlesApiKey}
            onChange={set("openSubtitlesApiKey")}
          />
          {(d.openSubtitlesApiKeySet || d.openSubtitlesApiKey) && (
            <div className="grid gap-4 sm:grid-cols-2">
              <Field label={t("OpenSubtitles username")} help={t("Optional. Signing in allows more downloads a day.")}>
                {(id) => <Input id={id} autoComplete="off" value={d.openSubtitlesUsername ?? ""} onChange={(e) => s.update({ openSubtitlesUsername: e.target.value })} />}
              </Field>
              <SecretField label={t("OpenSubtitles password")} help={t("Stored on the server and only sent to OpenSubtitles.")} isSet={!!d.openSubtitlesPasswordSet} value={d.openSubtitlesPassword} onChange={set("openSubtitlesPassword")} />
            </div>
          )}
        </Card>
        <Card title={t("Ratings")} description={t("IMDb, Rotten Tomatoes and Metacritic scores for movies and shows, from OMDb.")}>
          <SecretField
            label={t("OMDb API key")}
            help={t("Optional. Free keys (omdbapi.com) allow {count} lookups a day; a large library fills in over a few days.", { count: 1000 })}
            isSet={!!d.omdbApiKeySet}
            value={d.omdbApiKey}
            onChange={set("omdbApiKey")}
          />
          <Field label={t("Daily lookup limit")} help={t("Keep below your key's daily allowance. Ratings refresh every 30 days.")}>
            {(id) => <Input id={id} type="number" min={1} value={d.omdbDailyLimit ?? 950} onChange={(e) => s.update({ omdbDailyLimit: Number(e.target.value) })} />}
          </Field>
        </Card>
        <Card title={t("Anime")}>
          <Field label={t("Default episode numbering")} help={t("Seasonal matches TVDB-style seasons. Absolute numbers episodes 1…n. Each show can override this.")}>
            {(id) => (
              <Select id={id} value={d.animeEpisodeOrdering} onChange={(e) => s.update({ animeEpisodeOrdering: e.target.value as "seasonal" | "absolute" })}>
                <option value="seasonal">{t("Seasonal")}</option>
                <option value="absolute">{t("Absolute")}</option>
              </Select>
            )}
          </Field>
        </Card>
      </div>
      <SaveBar dirty={s.dirty} saving={s.saving} error={s.error} savedAt={s.savedAt} onSave={s.save} onReset={s.reset} />
    </>
  );
}


const fmtMbps = (v: number) => (v >= 100 ? Math.round(v).toLocaleString(locale()) : v.toLocaleString(locale(), { minimumFractionDigits: 1, maximumFractionDigits: 1 }));

/**
 * "Test internet speed": the server measures against Cloudflare's speed test (~20 s),
 * then "Use as upload speed" fills and saves 90% of the measured upload.
 */
function SpeedTest({ draft, onUse }: { draft: ServerSettings["remoteAccess"]; onUse: (kbps: number) => void }) {
  const test = useMutation({ mutationFn: () => unwrap(api.POST("/system/speedtest")) });
  const update = useUpdateSettings();
  const [savedKbps, setSavedKbps] = useState<number | null>(null);
  const r = test.data;
  const suggested = r ? Math.round(r.uploadMbps * 1000 * 0.9) : 0;
  const use = () => {
    onUse(suggested);
    // Saves the section as shown, with the new upload speed.
    update.mutate({ remoteAccess: { ...draft, uploadSpeedKbps: suggested } as ServerSettingsUpdate["remoteAccess"] }, { onSuccess: () => setSavedKbps(suggested) });
  };
  return (
    <div className="space-y-2 rounded-md border border-border bg-surface-2/50 p-3" data-testid="speed-test">
      <div className="flex flex-wrap items-center gap-3">
        <Button
          size="sm"
          type="button"
          loading={test.isPending}
          onClick={() => {
            setSavedKbps(null);
            test.mutate();
          }}
        >
          {!test.isPending && <Gauge className="size-4" />} {r ? t("Test again") : t("Test internet speed")}
        </Button>
        {test.isPending && (
          <span className="text-sm text-muted" role="status">
            {t("Testing… about 20 seconds")}
          </span>
        )}
      </div>
      {test.isError && <Alert tone="error">{test.error.message}</Alert>}
      {r && !test.isPending && (
        <div className="space-y-2">
          <p className="text-sm text-text" data-testid="speed-result">
            {t("Download {download} Mbps · Upload {upload} Mbps · Latency {latency} ms", { download: fmtMbps(r.downloadMbps), upload: fmtMbps(r.uploadMbps), latency: Math.round(r.latencyMs) })}
            {r.server ? ` · ${t("via {server}", { server: r.server })}` : ""}
          </p>
          <div className="flex flex-wrap items-center gap-3">
            <Button size="sm" variant="primary" type="button" onClick={use} loading={update.isPending} disabled={suggested <= 0}>
              {t("Use as upload speed")}
            </Button>
            {savedKbps !== null && !update.isPending && (
              <span className="text-sm text-success" role="status">
                {t("Saved {speed} Mbps", { speed: fmtMbps(savedKbps / 1000) })}
              </span>
            )}
          </div>
          <p className="text-xs text-muted">{t("Uses {speed} Mbps, 90% of the measured upload, to leave headroom for everything else on your connection.", { speed: fmtMbps(suggested / 1000) })}</p>
          {update.isError && <Alert tone="error">{update.error.message}</Alert>}
        </div>
      )}
      <p className="text-xs text-faint">{t("The test runs from the server against Cloudflare’s speed test, so it measures the server’s own connection.")}</p>
    </div>
  );
}
