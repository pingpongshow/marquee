import { useQuery } from "@tanstack/react-query";
import { Link } from "@tanstack/react-router";
import {
  AlertTriangle,
  ArrowUpCircle,
  ArrowUpToLine,
  Check,
  ChevronDown,
  Download,
  HardDriveDownload,
  Languages,
  Library,
  Loader2,
  Pause,
  Play,
  RotateCcw,
  ShieldCheck,
  X,
} from "lucide-react";
import { meQuery } from "@/api/queries";
import { Menu, MenuItem } from "@/components/Menu";
import { Alert, Badge, Button, Spinner } from "@/components/ui";
import { toast } from "@/components/Toast";
import { languageName } from "@/features/browse/format";
import { t, tk, tn } from "@/i18n";
import {
  saveActive,
  useSaveAction,
  useSaveVod,
  vodSavesQuery,
  type VodLibraryMatch,
  type VodLibraryRollup,
  type VodSave,
  type VodSaveDestinationRef,
  type VodSaveState,
} from "./vodApi";

// Saving films and episodes on demand into the library: admins, and people allowed VOD
// downloads (the pages show the buttons when the server says canSave). Upgrades, which
// replace the library's copy, and the download queue are for admins.

export function useIsAdmin() {
  return !!useQuery(meQuery).data?.isAdmin;
}

/** "Saving 42%", "Queued", "Saved"… for a film's or episode's latest save. */
export function saveLabel(s?: VodSaveState | null): string {
  switch (s?.state) {
    case "queued":
      return t("Queued");
    case "downloading":
      return t("Saving {percent}%", { percent: Math.floor((s.progress ?? 0) * 100) });
    case "processing":
      return t("Converting {percent}%", { percent: Math.floor((s.progress ?? 0) * 100) });
    case "verifying":
      return t("Verifying");
    case "paused":
      return t("Paused");
    case "done":
      return t("Saved");
    case "skipped":
      return t("In library");
    case "failed":
      return t("Save failed");
    default:
      return t("Save to library");
  }
}

const codecNames: Record<string, string> = { h264: "H.264", hevc: "HEVC", av1: "AV1", vp9: "VP9", mpeg2video: "MPEG-2" };

/** "1080p HEVC" for a button; the full summary (with HDR and bitrate) goes in tooltips. */
export function shortQuality(q?: VodLibraryMatch["quality"]) {
  if (!q) return "";
  const codec = q.codec ? (codecNames[q.codec.toLowerCase()] ?? q.codec.toUpperCase()) : "";
  return [q.resolution ? `${q.resolution}p` : "", codec].filter(Boolean).join(" ");
}

/** Both copies' quality and why, for a tooltip. */
export function libraryTitle(l?: VodLibraryMatch | null) {
  if (!l || l.verdict === "none") return "";
  return [
    t("This copy: {quality}", { quality: l.quality?.summary || t("quality not known yet") }),
    t("Library: {quality}", { quality: l.libraryQuality?.summary || t("quality not known") }),
    l.reason,
  ].join("\n");
}

/**
 * What a film's or episode's save button offers, given how it compares with the library.
 * Upgrading (replacing the library's copy) is for admins.
 */
export function libraryAction(l?: VodLibraryMatch | null, admin = true): { can: boolean; upgrade: boolean; label: string } {
  switch (l?.verdict) {
    case "better": {
      if (!admin) return { can: false, upgrade: false, label: t("In library (an admin can upgrade it)") };
      const from = shortQuality(l.libraryQuality);
      const quality = shortQuality(l.quality) || t("better");
      return {
        can: true,
        upgrade: true,
        label: from ? t("Upgrade ({quality} → replaces {from})", { quality, from }) : t("Upgrade ({quality})", { quality }),
      };
    }
    case "same":
      return { can: false, upgrade: false, label: l.pending ? t("In library (checking quality…)") : t("In library (same quality)") };
    case "worse":
      return { can: false, upgrade: false, label: t("In library (better quality)") };
  }
  return { can: true, upgrade: false, label: t("Save to library") };
}

/** The result of queueing saves; admins get a link to the download queue. */
export function toastResult(r: { queued: number; already: number; skipped: number; upgrades?: number }, admin = true) {
  const parts = [
    r.queued &&
      (r.upgrades
        ? tn("{queued} queued ({count} upgrade)", "{queued} queued ({count} upgrades)", r.upgrades, { queued: r.queued })
        : tn("{count} queued", "{count} queued", r.queued)),
    r.already && tn("{count} already queued or saved", "{count} already queued or saved", r.already),
    r.skipped && tn("{count} already in the library", "{count} already in the library", r.skipped),
  ].filter(Boolean);
  toast(parts.length ? parts.join(", ") : t("Nothing to save"), admin ? { link: { to: "/vod/saves", label: t("Downloads") } } : undefined);
}

/** Where a film's or episode's page can save to: the default folder and the extra save folders. */
export type SaveTargets = { saveDefault?: boolean; saveDestinations?: VodSaveDestinationRef[] };

/** A save option: the default folder (no id) or a save folder from Settings. */
type SaveOption = { id?: string; name?: string };

/** The options in order: the default folder first (when it's set), then the save folders. */
function saveOptions(t?: SaveTargets): SaveOption[] {
  return [...(t?.saveDefault === false ? [] : [{}]), ...(t?.saveDestinations ?? [])];
}

// Shown with t(upgradeNote).
const upgradeNote = tk("Upgrade replaces the copy in its current folder");

/** "Save to Anime" for a save folder, the label as it is for the default one. */
function withDest(label: string, o?: SaveOption) {
  return o?.name ? t("{action} to {folder}", { action: label, folder: o.name }) : label;
}

/**
 * The menu beside a save button listing the other places to save to ("Save to Anime"),
 * showing the same disabled and upgrade states as the button.
 */
function SaveToMenu({
  options,
  verb,
  upgrade,
  disabled,
  onPick,
  floating,
}: {
  options: SaveOption[];
  verb: string;
  upgrade?: boolean;
  disabled?: boolean;
  onPick: (o: SaveOption) => void;
  floating?: boolean;
}) {
  if (options.length === 0) return null;
  return (
    <Menu label={t("Save to another folder")} trigger={<ChevronDown className="size-4" />} align="left" floating={floating}>
      {options.map((o) => (
        <MenuItem
          key={o.id ?? ""}
          disabled={disabled}
          onClick={() => onPick(o)}
          icon={upgrade ? <ArrowUpCircle className="text-accent" /> : <HardDriveDownload />}
        >
          <span className="min-w-0">
            <span className="block">
              {o.name ? t("{action} to {folder}", { action: verb, folder: o.name }) : t("{action} to the default folder", { action: verb })}
            </span>
            {upgrade && <span className="block text-xs text-muted">{t(upgradeNote)}</span>}
          </span>
        </MenuItem>
      ))}
    </Menu>
  );
}

/**
 * A film page's save button with its state: Save, Upgrade (replacing the library's copy),
 * or, when the library has it as well or better, disabled with the reason. With save folders
 * besides the default one, a menu beside it offers "Save to Anime" and so on.
 */
export function SaveMovieButton({
  movieId,
  save,
  library,
  targets,
}: {
  movieId: number;
  save?: VodSaveState | null;
  library?: VodLibraryMatch | null;
  targets?: SaveTargets;
}) {
  const admin = useIsAdmin();
  const m = useSaveVod();
  const state = save?.state;
  const busy = saveActive(state) || state === "paused";
  const done = state === "done" || state === "skipped";
  const action = libraryAction(library, admin);
  const [main, ...more] = saveOptions(targets);
  // A save on its way, or just finished, shows its state; otherwise what the library allows.
  const showSave = busy || state === "failed" || (done && action.can && !action.upgrade);
  const label = showSave
    ? state === "failed"
      ? t("Save failed — try again")
      : saveLabel(save)
    : action.upgrade
      ? action.label
      : withDest(action.label, main);
  const disabled = busy || m.isPending || !action.can || (done && !action.upgrade);
  const run = (o?: SaveOption) =>
    m.mutate(
      { movieId, upgrade: action.upgrade, destination: o?.id },
      { onSuccess: (r) => toastResult(r, admin), onError: (e) => toast(e.message, { tone: "error" }) },
    );
  return (
    <div className="inline-flex items-center">
      <Button
        variant="ghost"
        onClick={() => run(main)}
        disabled={disabled}
        title={
          save?.error ||
          [libraryTitle(library), action.upgrade ? t(upgradeNote) : ""].filter(Boolean).join("\n") ||
          (done
            ? t("Already in the library")
            : main?.name
              ? t("Save a copy into the {folder} folder", { folder: main.name })
              : t("Save a copy into the library's movies folder"))
        }
      >
        {showSave && done ? (
          <Check className="size-4 text-success" />
        ) : busy || library?.pending ? (
          <Loader2 className="size-4 animate-spin" />
        ) : state === "failed" ? (
          <AlertTriangle className="size-4 text-danger" />
        ) : action.upgrade ? (
          <ArrowUpCircle className="size-4 text-accent" />
        ) : !action.can ? (
          <Library className="size-4" />
        ) : (
          <HardDriveDownload className="size-4" />
        )}
        {label}
      </Button>
      <SaveToMenu options={more} verb={action.upgrade ? t("Upgrade") : t("Save")} upgrade={action.upgrade} disabled={disabled} onPick={run} />
      {library?.addsLanguage && <SaveLanguageButton movieId={movieId} language={library.addsLanguage} disabled={busy} />}
    </div>
  );
}

/**
 * Saves a film beside the library's copy as another version named for an audio language the
 * library's copy lacks ("Save English version"), whatever the two copies' quality (LIVE-6).
 */
export function SaveLanguageButton({ movieId, language, disabled }: { movieId: number; language: string; disabled?: boolean }) {
  const admin = useIsAdmin();
  const m = useSaveVod();
  const name = languageName(language);
  return (
    <Button
      variant="ghost"
      onClick={() =>
        m.mutate(
          { movieId, language },
          { onSuccess: (r) => toastResult(r, admin), onError: (e) => toast(e.message, { tone: "error" }) },
        )
      }
      loading={m.isPending}
      disabled={disabled}
      title={t(
        "The library's copy has no {language} audio. Save this copy beside it as another version, which plays for people who listen in {language}.",
        { language: name },
      )}
    >
      {!m.isPending && <Languages className="size-4" />}
      {t("Save {language} version", { language: name })}
    </Button>
  );
}

/**
 * Save buttons for a show or one season: "Save missing (N)" queues the episodes the library
 * lacks; "Upgrade (M)" also queues those better than the library's copies, replacing them.
 * With save folders besides the default one, a menu beside "Save missing" offers them.
 */
export function SaveSeriesButton({
  seriesId,
  season,
  label,
  library,
  targets,
}: {
  seriesId: number;
  season?: number;
  label: string;
  library?: VodLibraryRollup | null;
  targets?: SaveTargets;
}) {
  const admin = useIsAdmin();
  const m = useSaveVod();
  const [main, ...more] = saveOptions(targets);
  const run = (includeUpgrades: boolean, o?: SaveOption) =>
    m.mutate(
      { seriesId, season, includeUpgrades, destination: o?.id },
      { onSuccess: (r) => toastResult(r, admin), onError: (e) => toast(e.message, { tone: "error" }) },
    );
  const folder = main?.name;
  if (!library)
    return (
      <div className="inline-flex items-center">
        <Button
          size="sm"
          variant="ghost"
          onClick={() => run(false, main)}
          loading={m.isPending}
          title={
            folder
              ? t("Save copies of the episodes into the {folder} folder", { folder })
              : t("Save copies of the episodes into the library's shows folder")
          }
        >
          {!m.isPending && <HardDriveDownload className="size-4" />} {withDest(label, main)}
        </Button>
        <SaveToMenu options={more} verb={label} disabled={m.isPending} onPick={(o) => run(false, o)} />
      </div>
    );
  const have = library.same + library.worse;
  const checking = library.pending ? ` ${tn("{count} still being checked.", "{count} still being checked.", library.pending)}` : "";
  const missing = library.none ? t("Save missing ({count})", { count: library.none }) : t("Nothing missing");
  const none = library.none;
  // Save the N episodes this show or season lacks, into the save folder or the default one.
  const saveMissing =
    season == null
      ? folder
        ? tn(
            "Save the {count} episode of this show the library doesn't have into the {folder} folder.",
            "Save the {count} episodes of this show the library doesn't have into the {folder} folder.",
            none,
            { folder },
          )
        : tn(
            "Save the {count} episode of this show the library doesn't have into the library's shows folder.",
            "Save the {count} episodes of this show the library doesn't have into the library's shows folder.",
            none,
          )
      : folder
        ? tn(
            "Save the {count} episode of this season the library doesn't have into the {folder} folder.",
            "Save the {count} episodes of this season the library doesn't have into the {folder} folder.",
            none,
            { folder },
          )
        : tn(
            "Save the {count} episode of this season the library doesn't have into the library's shows folder.",
            "Save the {count} episodes of this season the library doesn't have into the library's shows folder.",
            none,
          );
  const better = library.better;
  const replace = !none
    ? tn(
        "Replace the library's copies of {count} episode with better ones. Upgrade replaces the copy in its current folder; the old files go to the media trash.",
        "Replace the library's copies of {count} episodes with better ones. Upgrade replaces the copy in its current folder; the old files go to the media trash.",
        better,
      )
    : folder
      ? tn(
          "Replace the library's copies of {count} episode with better ones, and save the {missing} missing into the {folder} folder. Upgrade replaces the copy in its current folder; the old files go to the media trash.",
          "Replace the library's copies of {count} episodes with better ones, and save the {missing} missing into the {folder} folder. Upgrade replaces the copy in its current folder; the old files go to the media trash.",
          better,
          { missing: none, folder },
        )
      : tn(
          "Replace the library's copies of {count} episode with better ones, and save the {missing} missing into the library's shows folder. Upgrade replaces the copy in its current folder; the old files go to the media trash.",
          "Replace the library's copies of {count} episodes with better ones, and save the {missing} missing into the library's shows folder. Upgrade replaces the copy in its current folder; the old files go to the media trash.",
          better,
          { missing: none },
        );
  return (
    <>
      <div className="inline-flex items-center">
        <Button
          size="sm"
          variant="ghost"
          onClick={() => run(false, main)}
          loading={m.isPending}
          disabled={library.none === 0}
          title={
            library.none
              ? `${saveMissing}${have ? ` ${tn("{count} already in the library as well or better.", "{count} already in the library as well or better.", have)}` : ""}${checking}`
              : `${season == null ? t("The library has every episode of this show.") : t("The library has every episode of this season.")}${checking}`
          }
        >
          {!m.isPending && <HardDriveDownload className="size-4" />} {library.none ? withDest(missing, main) : missing}
        </Button>
        <SaveToMenu
          options={more}
          verb={t("Save missing ({count})", { count: library.none })}
          disabled={m.isPending || library.none === 0}
          onPick={(o) => run(false, o)}
        />
      </div>
      {admin && library.better > 0 && (
        <Button
          size="sm"
          variant="ghost"
          onClick={() => run(true, main)}
          disabled={m.isPending}
          title={replace}
        >
          <ArrowUpCircle className="size-4 text-accent" /> {t("Upgrade ({count})", { count: library.better })}
        </Button>
      )}
    </>
  );
}

/**
 * An episode row's save icon, showing its state and how it compares with the library. With
 * save folders besides the default one, it opens a menu of where to save to.
 */
export function SaveEpisodeIcon({
  episodeId,
  save,
  library,
  targets,
}: {
  episodeId: number;
  save?: VodSaveState | null;
  library?: VodLibraryMatch | null;
  targets?: SaveTargets;
}) {
  const admin = useIsAdmin();
  const m = useSaveVod();
  const state = save?.state;
  const action = libraryAction(library, admin);
  const idle = !state || state === "failed" || state === "cancelled" || ((state === "done" || state === "skipped") && action.upgrade);
  const can = idle && action.can;
  const label = idle ? action.label : saveLabel(save);
  const options = saveOptions(targets);
  const run = (o?: SaveOption) =>
    m.mutate({ episodeId, upgrade: action.upgrade, destination: o?.id }, { onError: (e) => toast(e.message, { tone: "error" }) });
  const icon =
    idle && action.upgrade && !m.isPending ? (
      <ArrowUpCircle className="size-4 text-accent" />
    ) : idle && !action.can ? (
      library?.pending ? <Loader2 className="size-4 animate-spin text-faint" /> : <Library className="size-4 text-success" />
    ) : state === "done" || state === "skipped" ? (
      <HardDriveDownload className="size-4 text-success" />
    ) : saveActive(state) || m.isPending ? (
      <>
        <Loader2 className="size-4 animate-spin text-accent" />
        {state === "downloading" && <span className="text-muted">{Math.floor((save?.progress ?? 0) * 100)}%</span>}
      </>
    ) : state === "paused" ? (
      <Pause className="size-4 text-muted" />
    ) : state === "failed" ? (
      <AlertTriangle className="size-4 text-danger" />
    ) : (
      <Download className="size-4 text-faint" />
    );
  // Where to save to, when there's a choice (an upgrade has none: it replaces the copy where it is).
  if (can && !m.isPending && !action.upgrade && options.length > 1)
    return (
      <Menu label={label} trigger={<span className="inline-flex items-center gap-1 text-xs">{icon}</span>} floating>
        {options.map((o) => (
          <MenuItem key={o.id ?? ""} onClick={() => run(o)} icon={<HardDriveDownload />}>
            {withDest(t("Save"), o)}
          </MenuItem>
        ))}
      </Menu>
    );
  return (
    <button
      onClick={() => can && run(options[0])}
      disabled={!can || m.isPending}
      className="inline-flex items-center gap-1 rounded-full p-1.5 text-xs hover:bg-surface-2 disabled:cursor-default disabled:hover:bg-transparent"
      aria-label={idle && !action.upgrade ? withDest(label, options[0]) : label}
      title={[save?.error, idle && !action.upgrade ? withDest(label, options[0]) : label, action.upgrade && idle ? t(upgradeNote) : "", libraryTitle(library)]
        .filter(Boolean)
        .join("\n")}
    >
      {icon}
    </button>
  );
}

/** The header link to the download queue in Settings → VOD (admins only). */
export function SavesLink() {
  const admin = useIsAdmin();
  if (!admin) return null;
  return (
    <Link to="/settings/$section" params={{ section: "vod" }} hash="downloads" className="inline-flex items-center gap-1.5 text-sm text-muted hover:text-text">
      <HardDriveDownload className="size-4" /> {t("Downloads")}
    </Link>
  );
}

function bytes(n?: number) {
  if (!n) return "0 MB";
  if (n >= 1 << 30) return `${(n / (1 << 30)).toFixed(1)} GB`;
  return `${Math.round(n / (1 << 20))} MB`;
}

function eta(s?: number) {
  if (!s) return "";
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  return h
    ? t("{hours} h {minutes} min left", { hours: h, minutes: m })
    : m
      ? t("{minutes} min left", { minutes: m })
      : t("{seconds} s left", { seconds: s });
}

// Shown with t(stateText[state]).
const stateText: Record<VodSave["state"], string> = {
  queued: tk("Queued"),
  downloading: tk("Downloading"),
  processing: tk("Converting"),
  verifying: tk("Verifying"),
  paused: tk("Paused"),
  done: tk("Saved"),
  failed: tk("Failed"),
  cancelled: tk("Cancelled"),
  skipped: tk("Skipped"),
};

function SaveRow({ v }: { v: VodSave }) {
  const act = useSaveAction();
  const run = (action: "cancel" | "retry" | "top" | "pause" | "resume") =>
    act.mutate({ id: v.id, action }, { onError: (e) => toast(e.message, { tone: "error" }) });
  const pct =
    v.state === "processing" || v.state === "verifying"
      ? (v.progress ?? 0) * 100
      : v.bytesTotal
        ? (v.bytesDone / v.bytesTotal) * 100
        : 0;
  const running = v.state === "downloading" || v.state === "processing" || v.state === "verifying";
  const details = [
    v.sourceName,
    v.bytesTotal ? t("{done} of {total}", { done: bytes(v.bytesDone), total: bytes(v.bytesTotal) }) : v.bytesDone ? bytes(v.bytesDone) : "",
    v.state === "downloading" && v.speedBps ? `${bytes(v.speedBps)}/s` : "",
    v.state === "downloading" ? eta(v.etaSeconds) : "",
    v.quality !== "original" ? v.quality : "",
  ].filter(Boolean);
  return (
    <li className="space-y-2 py-3" data-testid="vod-save">
      <div className="flex flex-wrap items-start gap-3">
        <div className="min-w-0 flex-1">
          <div className="flex flex-wrap items-center gap-2">
            <span className="font-medium">{v.title}</span>
            {v.destinationName && (
              <span className="text-sm text-muted" title={v.destinationFolder}>
                → {v.destinationName}
              </span>
            )}
            <Badge tone={v.state === "failed" ? "danger" : running || v.state === "done" ? "accent" : "muted"}>
              {v.state === "done" && v.replacedPath
                ? t("Upgraded")
                : v.state === "downloading" && (v.connections ?? 0) > 1
                  ? tn("Downloading ({count} connection)", "Downloading ({count} connections)", v.connections ?? 0)
                  : t(stateText[v.state])}
            </Badge>
            {v.upgrade && v.state !== "done" && (
              <span
                className="inline-flex items-center gap-1 text-xs text-accent"
                title={t("Replaces the library's copy, which goes to the media trash once this one is verified")}
              >
                <ArrowUpCircle className="size-3.5" /> {t("Upgrade")}
              </span>
            )}
            {v.verified && (
              <span className="inline-flex items-center gap-1 text-xs text-success" title={v.verifyNote}>
                <ShieldCheck className="size-3.5" /> {t("Verified")}
              </span>
            )}
          </div>
          <div className="mt-0.5 truncate font-mono text-xs text-faint" title={v.targetPath}>
            {v.targetPath}
          </div>
          {v.replacedPath && (
            <div className="mt-0.5 truncate text-xs text-muted" title={v.replacedPath}>
              {t("Replaced {path} (moved to the media trash)", { path: v.replacedPath })}
            </div>
          )}
          {details.length > 0 && <div className="mt-0.5 text-xs text-muted">{details.join(" · ")}</div>}
          {v.noLibrary && (
            <div className="mt-0.5 flex items-center gap-1 text-xs text-accent">
              <AlertTriangle className="size-3.5 shrink-0" />{" "}
              {t("No library includes this folder, so saved titles won't appear in Marquee until you add it to a library.")}
            </div>
          )}
          {v.state === "queued" && v.pauseReason && <div className="mt-0.5 text-xs text-muted">{v.pauseReason}</div>}
          {v.error && v.state !== "skipped" && (
            <div className={v.state === "failed" ? "mt-0.5 text-xs text-danger" : "mt-0.5 text-xs text-muted"}>{v.error}</div>
          )}
          {v.state === "skipped" && v.error && <div className="mt-0.5 text-xs text-muted">{v.error}</div>}
        </div>
        <div className="flex shrink-0 items-center gap-1">
          {v.state === "queued" && (
            <Button size="sm" variant="ghost" onClick={() => run("top")} title={t("Move to top")} aria-label={t("Move to top")}>
              <ArrowUpToLine className="size-4" />
            </Button>
          )}
          {(v.state === "queued" || running) && (
            <Button size="sm" variant="ghost" onClick={() => run("pause")} title={t("Pause")} aria-label={t("Pause")}>
              <Pause className="size-4" />
            </Button>
          )}
          {v.state === "paused" && (
            <Button size="sm" variant="ghost" onClick={() => run("resume")} title={t("Resume")} aria-label={t("Resume")}>
              <Play className="size-4" />
            </Button>
          )}
          {(v.state === "failed" || v.state === "cancelled") && (
            <Button size="sm" variant="ghost" onClick={() => run("retry")} title={t("Retry")} aria-label={t("Retry")}>
              <RotateCcw className="size-4" />
            </Button>
          )}
          {(v.state === "queued" || v.state === "paused" || v.state === "failed" || running) && (
            <Button size="sm" variant="ghost" onClick={() => run("cancel")} title={t("Cancel")} aria-label={t("Cancel")}>
              <X className="size-4" />
            </Button>
          )}
        </div>
      </div>
      {(running || ((v.state === "queued" || v.state === "paused" || v.state === "failed") && pct > 0)) && (
        <div className="h-1.5 overflow-hidden rounded-full bg-surface-3" role="progressbar" aria-valuenow={Math.round(pct)}>
          <div className="h-full bg-accent transition-[width]" style={{ width: `${Math.min(100, pct)}%` }} />
        </div>
      )}
    </li>
  );
}

/** The download queue (Settings → VOD): progress, speed, ETA, errors and the controls (admins only). */
export function VodDownloadsPanel() {
  const admin = useIsAdmin();
  const q = useQuery({ ...vodSavesQuery, enabled: admin });
  const act = useSaveAction();
  if (!admin) return null;
  if (q.isPending) return <Spinner />;
  if (q.isError) return <Alert tone="error">{q.error.message}</Alert>;
  const d = q.data;
  // Failed saves have their own list and stay until retried or cleared; finished ones are
  // the done, cancelled and skipped history.
  const failed = d.saves.filter((v) => v.state === "failed");
  const finished = d.saves.filter((v) => ["done", "cancelled", "skipped"].includes(v.state));
  const waiting = d.saves.filter((v) => v.state !== "failed" && !finished.includes(v));
  return (
    <section id="downloads" className="scroll-mt-4 space-y-4">
      <div className="flex flex-wrap items-center gap-3">
        <h2 className="text-lg font-semibold">{t("Downloads")}</h2>
        <div className="ml-auto flex flex-wrap gap-2">
          <Button size="sm" onClick={() => act.mutate({ action: d.paused ? "resume" : "pause" })}>
            {d.paused ? <Play className="size-4" /> : <Pause className="size-4" />} {d.paused ? t("Resume queue") : t("Pause queue")}
          </Button>
          <Button size="sm" variant="ghost" onClick={() => act.mutate({ action: "clear" })} disabled={finished.length === 0}>
            {t("Clear finished")}
          </Button>
        </div>
      </div>
      {!d.moviesFolderSet && !d.showsFolderSet && <Alert>{t("Choose where saves go under Saving to library, below.")}</Alert>}
      {d.paused && <Alert>{t("The queue is paused. Saves keep what they downloaded and continue when it resumes.")}</Alert>}
      {waiting.length === 0 ? (
        <p className="text-sm text-muted">{t("Nothing waiting. Save films and episodes from their pages on VOD Movies and VOD Shows.")}</p>
      ) : (
        <ul className="divide-y divide-border rounded-lg bg-surface px-4">
          {waiting.map((v) => (
            <SaveRow key={v.id} v={v} />
          ))}
        </ul>
      )}
      {failed.length > 0 && (
        <div className="space-y-2">
          <div className="flex items-center gap-3">
            <h3 className="text-sm font-semibold text-danger">{t("Failed ({count})", { count: failed.length })}</h3>
            <Button size="sm" variant="ghost" className="ml-auto" onClick={() => act.mutate({ action: "clearFailed" })}>
              {t("Clear failed")}
            </Button>
          </div>
          <p className="text-xs text-muted">
            {t("Failed downloads stay here until you retry or clear them; they keep what they downloaded, so Retry continues from there.")}
          </p>
          <ul className="divide-y divide-border rounded-lg bg-surface px-4">
            {failed.map((v) => (
              <SaveRow key={v.id} v={v} />
            ))}
          </ul>
        </div>
      )}
      {finished.length > 0 && (
        <details>
          <summary className="cursor-pointer text-sm text-muted hover:text-text">{t("Finished ({count})", { count: finished.length })}</summary>
          <ul className="mt-2 divide-y divide-border rounded-lg bg-surface px-4">
            {finished.map((v) => (
              <SaveRow key={v.id} v={v} />
            ))}
          </ul>
        </details>
      )}
    </section>
  );
}
