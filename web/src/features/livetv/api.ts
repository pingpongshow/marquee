import {
  queryOptions,
  useMutation,
  useQueryClient,
} from "@tanstack/react-query";
import { ApiError, api, unwrap } from "@/api/client";
import { locale, t } from "@/i18n";

/** Deleting something that's already gone (a second click, another device) succeeded. */
const goneIsDone = (e: unknown) => {
  if (e instanceof ApiError && e.status === 404) return undefined;
  throw e;
};
import type { components } from "@/api/schema.gen";

export type LiveChannel = components["schemas"]["LiveChannel"];
export type LiveProgramme = components["schemas"]["LiveProgramme"];

export const liveStatusQuery = queryOptions({
  queryKey: ["livetv", "status"],
  queryFn: () => unwrap(api.GET("/livetv/status")),
  staleTime: 60_000,
  // Live TV shows only while it's usable (a source with channels this profile may watch), and
  // that can change while the tab is in the background or offline: check again on return.
  refetchOnWindowFocus: "always",
  refetchOnReconnect: "always",
});

export const liveGroupsQuery = queryOptions({
  queryKey: ["livetv", "groups"],
  queryFn: () => unwrap(api.GET("/livetv/groups")),
  staleTime: 5 * 60_000,
});

/** "all", "favorites", "recent", "hidden" or a group name. */
export type LiveFilter = string;

function filterParams(f: LiveFilter) {
  if (f === "favorites") return { favorites: true };
  if (f === "recent") return { recent: true };
  if (f === "hidden") return { hidden: true };
  if (f === "all") return {};
  return { group: f };
}

export const liveChannelsQuery = (f: LiveFilter) =>
  queryOptions({
    queryKey: ["livetv", "channels", f],
    queryFn: () =>
      unwrap(
        api.GET("/livetv/channels", { params: { query: filterParams(f) } }),
      ),
    refetchInterval: 60_000,
  });

export const liveGuideQuery = (f: LiveFilter, start: Date, end: Date) =>
  queryOptions({
    queryKey: ["livetv", "guide", f, start.toISOString(), end.toISOString()],
    queryFn: () =>
      unwrap(
        api.GET("/livetv/guide", {
          params: {
            query: {
              ...filterParams(f),
              start: start.toISOString(),
              end: end.toISOString(),
            },
          },
        }),
      ),
    staleTime: 60_000,
  });

export function useFavorite() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: ({ id, on }: { id: number; on: boolean }) =>
      on
        ? unwrap(
            api.PUT("/livetv/channels/{channelId}/favorite", {
              params: { path: { channelId: id } },
            }),
          )
        : unwrap(
            api.DELETE("/livetv/channels/{channelId}/favorite", {
              params: { path: { channelId: id } },
            }),
          ),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["livetv"] }),
  });
}

/** Hide a channel from the guide, or show it again (LIVE-4). */
export function useHideChannel() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: ({ id, hidden }: { id: number; hidden: boolean }) =>
      hidden
        ? unwrap(
            api.PUT("/livetv/channels/{channelId}/hidden", {
              params: { path: { channelId: id } },
            }),
          )
        : unwrap(
            api.DELETE("/livetv/channels/{channelId}/hidden", {
              params: { path: { channelId: id } },
            }),
          ),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["livetv"] }),
  });
}

export function minutesLeft(p: LiveProgramme, now = Date.now()) {
  return Math.max(0, Math.round((new Date(p.end).getTime() - now) / 60_000));
}

export function timeLabel(d: Date | string) {
  return new Date(d).toLocaleTimeString(locale(), {
    hour: "numeric",
    minute: "2-digit",
  });
}

// DVR (LIVE-5).
export type Recording = components["schemas"]["Recording"];
export type RecordingRule = components["schemas"]["RecordingRule"];

export const recordingsQuery = queryOptions({
  queryKey: ["livetv", "recordings"],
  queryFn: () => unwrap(api.GET("/livetv/recordings")),
  refetchInterval: 30_000,
});

export const recordingRulesQuery = queryOptions({
  queryKey: ["livetv", "rules"],
  queryFn: () => unwrap(api.GET("/livetv/recording-rules")),
});

/** All recordings the caller may see, or only the ones they scheduled. */
export type RecordingOwner = "all" | "me";

export const ownRecordingsQuery = (owner: RecordingOwner) =>
  queryOptions({
    queryKey: ["livetv", "recordings", owner],
    queryFn: () =>
      unwrap(api.GET("/livetv/recordings", { params: { query: { owner } } })),
    refetchInterval: 30_000,
  });

export const ownRecordingRulesQuery = (owner: RecordingOwner) =>
  queryOptions({
    queryKey: ["livetv", "rules", owner],
    queryFn: () =>
      unwrap(
        api.GET("/livetv/recording-rules", { params: { query: { owner } } }),
      ),
  });

export function useSchedule() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (body: {
      channelId: number;
      start: string;
      series?: boolean;
      anyChannel?: boolean;
    }) => unwrap(api.POST("/livetv/recordings", { body })),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["livetv"] }),
  });
}

export function useCancelRecording() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: ({ id, deleteFile }: { id: number; deleteFile?: boolean }) =>
      unwrap(
        api.DELETE("/livetv/recordings/{recordingId}", {
          params: { path: { recordingId: id }, query: { deleteFile } },
        }),
      ).catch(goneIsDone),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["livetv"] }),
  });
}

/** Stop a recording in progress: keep what was recorded, or delete it (LIVE-5). */
export function useStopRecording() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: ({ id, keep }: { id: number; keep: boolean }) =>
      unwrap(
        api.POST("/livetv/recordings/{recordingId}/stop", {
          params: { path: { recordingId: id } },
          body: { keep },
        }),
      ),
    onSettled: () => {
      void qc.invalidateQueries({ queryKey: ["livetv"] });
      void qc.invalidateQueries({ queryKey: ["activity"] });
    },
  });
}

export const stopDeleteConfirm = (title: string) =>
  t("Stop recording {title} and delete what has been recorded so far?", { title });

/** "12 min in · 48 min left" for a recording in progress. */
export function recordingProgress(r: Recording, now = Date.now()) {
  const start = new Date(r.start).getTime();
  const end = new Date(r.end).getTime();
  const fmt = (ms: number) => {
    const m = Math.max(0, Math.round(ms / 60_000));
    return m >= 60
      ? t("{hours} h {minutes} min", { hours: Math.floor(m / 60), minutes: m % 60 })
      : t("{minutes} min", { minutes: m });
  };
  const left = end - now;
  return left > 0
    ? t("{elapsed} in · {left} left", { elapsed: fmt(now - start), left: fmt(left) })
    : t("{elapsed} in · finishing", { elapsed: fmt(now - start) });
}

export function useDeleteRule() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (id: number) =>
      unwrap(
        api.DELETE("/livetv/recording-rules/{ruleId}", {
          params: { path: { ruleId: id } },
        }),
      ).catch(goneIsDone),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["livetv"] }),
  });
}

export function formatSize(bytes?: number) {
  if (!bytes) return "";
  const gb = bytes / 1e9;
  return gb >= 1 ? `${fixed(gb, 1)} GB` : `${fixed(bytes / 1e6, 0)} MB`;
}

/** A number with this many decimals, in the app's locale. */
function fixed(n: number, digits: number) {
  return n.toLocaleString(locale(), { minimumFractionDigits: digits, maximumFractionDigits: digits });
}

export type DvrUsage = components["schemas"]["DvrUsage"];

/** The signed-in user's DVR usage and quota (LIVE-5). */
export const recordingUsageQuery = queryOptions({
  queryKey: ["livetv", "usage"],
  queryFn: () => unwrap(api.GET("/livetv/recordings/usage")),
  refetchInterval: 60_000,
});

/** Admins: every user's DVR usage and quota. */
export const allRecordingUsageQuery = queryOptions({
  queryKey: ["livetv", "usage", "all"],
  queryFn: () => unwrap(api.GET("/admin/dvr/usage")),
});

/** "12.4 of 50 GB", or "12.4 GB" with no quota. */
export function usageLabel(u: DvrUsage) {
  const gb = (b: number) => fixed(b / 1e9, b >= 10e9 ? 0 : 1);
  return u.quotaBytes > 0
    ? t("{used} of {quota} GB", { used: gb(u.usedBytes), quota: gb(u.quotaBytes) })
    : t("{used} GB (no limit)", { used: gb(u.usedBytes) });
}
