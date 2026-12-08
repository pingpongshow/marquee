import { useQuery } from "@tanstack/react-query";
import { AlertTriangle, Plus, Trash2 } from "lucide-react";
import { useState } from "react";
import { Link } from "@tanstack/react-router";
import type { components } from "@/api/schema.gen";
import { Alert, Button, Card, Field, Input, Select, Spinner, Toggle } from "@/components/ui";
import { formatSize } from "@/features/livetv/api";
import { useUnfollowVodSeries, vodFollowsQuery } from "@/features/livetv/vodApi";
import { t, tn } from "@/i18n";
import { FolderBrowser } from "./FolderBrowser";
import { SaveBar } from "./SaveBar";
import { useSectionDraft } from "./useSectionDraft";

type Draft = components["schemas"]["VodSaveSettings"];
type Destination = components["schemas"]["VodSaveDestination"];

function FolderField({
  label,
  help,
  value,
  onChange,
  placeholder = t("Not set: saving is off"),
  clearable = true,
}: {
  label: string;
  help?: string;
  value: string;
  onChange: (v: string) => void;
  placeholder?: string;
  clearable?: boolean;
}) {
  const [browsing, setBrowsing] = useState(false);
  return (
    <Field label={label} help={help}>
      {(id) => (
        <div className="space-y-2">
          <div className="flex gap-2">
            <Input id={id} value={value} placeholder={placeholder} onChange={(e) => onChange(e.target.value)} className="font-mono" />
            <Button size="sm" variant="secondary" className="h-10" onClick={() => setBrowsing((b) => !b)}>
              {browsing ? t("Close") : t("Browse")}
            </Button>
            {clearable && value && (
              <Button size="sm" variant="ghost" className="h-10" onClick={() => onChange("")}>
                {t("Clear")}
              </Button>
            )}
          </div>
          {browsing && (
            <FolderBrowser
              initialPath={value || null}
              onPick={(p) => {
                onChange(p);
                setBrowsing(false);
              }}
            />
          )}
        </div>
      )}
    </Field>
  );
}

/**
 * More save folders besides the default Movies and Shows ones (e.g. Anime), offered as
 * "Save to Anime" beside the save buttons; each warns when no library includes it.
 */
function Destinations({ value, onChange }: { value: Destination[]; onChange: (v: Destination[]) => void }) {
  const set = (i: number, p: Partial<Destination>) =>
    onChange(value.map((d, j) => (j === i ? { ...d, ...p, ...("folder" in p ? { inLibrary: undefined } : {}) } : d)));
  const names = value.map((d) => d.name.trim().toLowerCase());
  return (
    <div className="space-y-3">
      <div>
        <div className="text-sm font-medium">{t("More save folders")}</div>
        <p className="text-sm text-muted">
          {t(
            "Folders besides the two above, such as an Anime folder. The save buttons offer them (“Save to Anime”); titles are named the same way inside them, and the library is checked the same way. An upgrade always replaces the library's copy in its current folder.",
          )}
        </p>
      </div>
      {value.map((d, i) => (
        <div key={d.id ?? `new-${i}`} className="space-y-3 rounded-md border border-border p-4" data-testid="vod-save-destination">
          <div className="grid gap-3 md:grid-cols-[minmax(0,1fr)_12rem_auto] md:items-end">
            <Field
              label={t("Name")}
              error={
                !d.name.trim()
                  ? t("Give it a name")
                  : names.indexOf(d.name.trim().toLowerCase()) !== i
                    ? t("Another save folder has this name")
                    : undefined
              }
            >
              {(id) => <Input id={id} value={d.name} placeholder={t("Anime")} onChange={(e) => set(i, { name: e.target.value })} />}
            </Field>
            <Field label={t("Saves")}>
              {(id) => (
                <Select id={id} value={d.kind} onChange={(e) => set(i, { kind: e.target.value as Destination["kind"] })}>
                  <option value="both">{t("Movies and shows")}</option>
                  <option value="movies">{t("Movies")}</option>
                  <option value="shows">{t("Shows")}</option>
                </Select>
              )}
            </Field>
            <Button
              size="sm"
              variant="ghost"
              className="h-10"
              onClick={() => onChange(value.filter((_, j) => j !== i))}
              aria-label={d.name ? t("Remove {name}", { name: d.name }) : t("Remove this save folder")}
            >
              <Trash2 className="size-4" /> {t("Remove")}
            </Button>
          </div>
          <FolderField
            label={t("Folder")}
            value={d.folder}
            placeholder={t("Choose a folder")}
            clearable={false}
            onChange={(v) => set(i, { folder: v })}
          />
          {d.inLibrary === false && (
            <p className="flex items-start gap-1.5 text-sm text-accent">
              <AlertTriangle className="mt-0.5 size-4 shrink-0" />
              {t("No library includes this folder, so saved titles won't appear in Marquee until you add it to a library.")}
            </p>
          )}
        </div>
      ))}
      <Button size="sm" onClick={() => onChange([...value, { name: "", folder: "", kind: "both" }])}>
        <Plus className="size-4" /> {t("Add a save folder")}
      </Button>
    </div>
  );
}

/** Settings → VOD → Saving to library (admins only). */
export function VodSaveSettings() {
  const s = useSectionDraft("vodSave");
  if (!s.draft) return <Spinner />;
  const d = s.draft as Draft;
  const update = (p: Partial<Draft>) => s.update(p);
  const transcode = d.quality === "transcode";
  return (
    <>
      <Card
        title={t("Saving to library")}
        description={
          <>
            {t(
              "Administrators can save films and episodes from Dispatcharr (Xtream Codes) sources into the library: a queue downloads them, verifies each file and moves it into these folders under the library's naming, then scans the library. The queue is under Downloads, above.",
            )}
          </>
        }
      >
        <div className="space-y-4">
          <FolderField
            label={t("Movies folder")}
            help={t("Films go into “Title (Year)/Title (Year) WEBDL-1080p.mkv” here. Use a folder of a movies library so they're scanned.")}
            value={d.moviesFolder ?? ""}
            onChange={(v) => update({ moviesFolder: v })}
          />
          <FolderField
            label={t("Shows folder")}
            help={t("Episodes go into “Show (Year)/Season 1/Show - S01E01 - Title WEBDL-1080p.mkv” here; an existing show folder is reused.")}
            value={d.showsFolder ?? ""}
            onChange={(v) => update({ showsFolder: v })}
          />
          <Destinations value={d.destinations ?? []} onChange={(v) => update({ destinations: v })} />
          <div className="grid gap-4 sm:grid-cols-2">
            <Field label={t("Quality")} help={t("Original keeps the file as it is (an MPEG-TS or other unusual container becomes MKV).")}>
              {(id) => (
                <Select id={id} value={d.quality ?? "original"} onChange={(e) => update({ quality: e.target.value as Draft["quality"] })}>
                  <option value="original">{t("Original")}</option>
                  <option value="remux">{t("Remux to MKV (every stream copied)")}</option>
                  <option value="transcode">{t("Transcode")}</option>
                </Select>
              )}
            </Field>
            <Field
              label={t("Saves at once per source")}
              help={t("Providers often allow one or two connections. When the source shares a server with a Live TV source that has Maximum streams set (Settings → Live TV), downloads use that source's free connections instead: as many saves at once (or connections for one large file, up to 4) as viewers and recordings leave free.")}
            >
              {(id) => (
                <Select id={id} value={d.concurrentPerSource ?? 1} onChange={(e) => update({ concurrentPerSource: Number(e.target.value) })}>
                  {[1, 2, 3, 4, 5].map((n) => (
                    <option key={n} value={n}>
                      {n}
                    </option>
                  ))}
                </Select>
              )}
            </Field>
          </div>
          {transcode && (
            <div className="grid gap-4 rounded-md border border-border p-4 sm:grid-cols-2">
              <Field label={t("Resolution")} help={t("A cap: smaller videos aren't upscaled.")}>
                {(id) => (
                  <Select id={id} value={d.maxHeight ?? 1080} onChange={(e) => update({ maxHeight: Number(e.target.value) as Draft["maxHeight"] })}>
                    <option value={2160}>2160p (4K)</option>
                    <option value={1080}>1080p</option>
                    <option value={720}>720p</option>
                    <option value={480}>480p</option>
                  </Select>
                )}
              </Field>
              <Field label={t("Video codec")} help={t("HEVC is about half the size of H.264 at the same quality. Uses the transcoder's encoders (NVENC, Quick Sync, else the CPU).")}>
                {(id) => (
                  <Select id={id} value={d.videoCodec ?? "hevc"} onChange={(e) => update({ videoCodec: e.target.value as Draft["videoCodec"] })}>
                    <option value="hevc">HEVC (H.265)</option>
                    <option value="h264">H.264</option>
                  </Select>
                )}
              </Field>
              <Field label={t("Video quality")} help={t("Constant quality (CRF/CQ), unless a bitrate is set.")}>
                {(id) => (
                  <Select id={id} value={d.videoQuality ?? "balanced"} onChange={(e) => update({ videoQuality: e.target.value as Draft["videoQuality"] })}>
                    <option value="high">{t("High")}</option>
                    <option value="balanced">{t("Balanced")}</option>
                    <option value="small">{t("Small files")}</option>
                  </Select>
                )}
              </Field>
              <Field label={t("Video bitrate (kbps)")} help={t("Optional; empty uses the quality above.")}>
                {(id) => (
                  <Input
                    id={id}
                    type="number"
                    min={0}
                    max={200000}
                    value={d.videoKbps || ""}
                    placeholder={t("Use the quality")}
                    onChange={(e) => update({ videoKbps: Number(e.target.value) || 0 })}
                  />
                )}
              </Field>
              <Field label={t("Audio")}>
                {(id) => (
                  <Select id={id} value={d.audio ?? "copy"} onChange={(e) => update({ audio: e.target.value as Draft["audio"] })}>
                    <option value="copy">{t("Copy (as it is)")}</option>
                    <option value="aac_stereo">{t("AAC stereo")}</option>
                    <option value="aac_51">{t("AAC up to 5.1")}</option>
                  </Select>
                )}
              </Field>
            </div>
          )}
          <Toggle
            label={t("Scan the library after saving")}
            help={t("Scans the library whose folder holds the saved file.")}
            checked={d.scanAfterSave ?? true}
            onChange={(v) => update({ scanAfterSave: v })}
          />
          <Toggle
            label={t("Skip titles already in the library")}
            help={t("By TMDB id, or when the file is already in its folder.")}
            checked={d.skipExisting ?? true}
            onChange={(v) => update({ skipExisting: v })}
          />
          <Toggle
            label={t("Pause while someone is watching")}
            help={t("Saves wait while something plays, and go on about 15 seconds after it stops. With Maximum streams known, downloads only give back the connections viewers need, and take them back about 15 seconds after they stop; recordings always get theirs.")}
            checked={d.pauseWhileWatching ?? true}
            onChange={(v) => update({ pauseWhileWatching: v })}
          />
          {(d.pauseWhileWatching ?? true) && (
            <Field label={t("Pause for")}>
              {(id) => (
                <Select id={id} value={d.pauseScope ?? "source"} onChange={(e) => update({ pauseScope: e.target.value as Draft["pauseScope"] })}>
                  <option value="source">{t("Watching from the same source (including its Live TV)")}</option>
                  <option value="any">{t("Any playback on the server (saves bandwidth and GPU)")}</option>
                </Select>
              )}
            </Field>
          )}
          <Toggle
            label={t("Retry failed saves")}
            help={t("Every few hours, failed saves are tried again from where they stopped.")}
            checked={d.retryFailed ?? true}
            onChange={(v) => update({ retryFailed: v })}
          />
          <Toggle
            label={t("Only during the maintenance window")}
            help={t("Off: downloads run any time. On: they run only inside the maintenance window set in Scheduled Tasks; outside it they stop and keep what they downloaded.")}
            checked={!!d.windowOnly}
            onChange={(v) => update({ windowOnly: v })}
          />
          <Toggle
            label={t("Let people follow series")}
            help={t("A Follow button on VOD shows: new episodes are saved through this queue as they appear, into the shows folder (or a save folder). Anyone with on-demand access who may record can follow; saved episodes count towards their recording quota with their recordings.")}
            checked={!!d.followEnabled}
            onChange={(v) => update({ followEnabled: v })}
          />
          {d.followEnabled && (
            <Field label={t("Size limit for a new follow (GB)")} help={t("What a new follow starts with; each person can change theirs. 0 = no limit (only their recording quota).")}>
              {(id) => (
                <Input
                  id={id}
                  type="number"
                  min={0}
                  step="any"
                  className="max-w-40"
                  value={d.followDefaultMaxGb ?? 0}
                  onChange={(e) => update({ followDefaultMaxGb: Math.max(0, Number(e.target.value) || 0) })}
                />
              )}
            </Field>
          )}
        </div>
      </Card>
      <FollowedSeries />
      <SaveBar dirty={s.dirty} saving={s.saving} error={s.error} savedAt={s.savedAt} onSave={s.save} onReset={s.reset} />
    </>
  );
}

/** Everyone's followed series, with what each saved and Unfollow (saved episodes stay). */
function FollowedSeries() {
  const follows = useQuery(vodFollowsQuery(true));
  const unfollow = useUnfollowVodSeries();
  const list = follows.data ?? [];
  if (follows.isPending || (list.length === 0 && !follows.isError)) return null;
  return (
    <Card title={t("Followed series")} description={t("Series people follow: their new episodes are saved automatically. Unfollowing keeps the episodes saved so far.")}>
      {follows.isError ? (
        <Alert tone="error">{follows.error.message}</Alert>
      ) : (
        <ul className="divide-y divide-border" data-testid="vod-follows-admin">
          {list.map((f) => (
            <li key={`${f.userId}-${f.seriesId}`} className="flex items-center gap-3 py-2">
              <div className="min-w-0 flex-1">
                <Link to="/vod/shows/$seriesId" params={{ seriesId: String(f.seriesId) }} className="font-medium hover:underline">
                  {f.title}
                </Link>
                <div className="truncate text-xs text-muted">
                  {[
                    f.userName,
                    tn("{count} episode", "{count} episodes", f.episodesSaved),
                    f.usedBytes ? formatSize(f.usedBytes) : "",
                    f.maxGb ? t("limit {size} GB", { size: f.maxGb }) : "",
                    f.episodesQueued ? tn("{count} saving", "{count} saving", f.episodesQueued) : "",
                    f.statusText ?? "",
                  ]
                    .filter(Boolean)
                    .join(" · ")}
                </div>
              </div>
              <Button
                size="sm"
                variant="ghost"
                disabled={unfollow.isPending && unfollow.variables?.seriesId === f.seriesId && unfollow.variables?.userId === f.userId}
                onClick={() => unfollow.mutate({ seriesId: f.seriesId, userId: f.userId })}
              >
                {t("Unfollow")}
              </Button>
            </li>
          ))}
        </ul>
      )}
    </Card>
  );
}
