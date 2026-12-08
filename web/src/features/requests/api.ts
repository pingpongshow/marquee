import {
  queryOptions,
  useMutation,
  useQueryClient,
} from "@tanstack/react-query";
import { api, unwrap } from "@/api/client";
import type { components } from "@/api/schema.gen";
import { tk } from "@/i18n";

export type DiscoverItem = components["schemas"]["DiscoverItem"];
export type MediaRequest = components["schemas"]["MediaRequest"];
export type Availability = components["schemas"]["Availability"];

export const requestsStatusQuery = queryOptions({
  queryKey: ["requests", "status"],
  queryFn: () => unwrap(api.GET("/requests/status")),
  staleTime: 60_000,
});

export const allRequestsQuery = queryOptions({
  queryKey: ["requests", "list", "all"],
  queryFn: () =>
    unwrap(api.GET("/requests", { params: { query: { scope: "all" } } })),
});

/** Everything about requests is refreshed together after a change. */
export function useRequestAction<T>(fn: (v: T) => Promise<unknown>) {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: fn,
    // Also after a failure (already decided elsewhere, say): the list shows where it stands.
    onSettled: () => qc.invalidateQueries({ queryKey: ["requests"] }),
  });
}

/** English, marked with tk(): show with t(label). */
export const availabilityLabel: Record<Availability, string> = {
  none: "",
  pending: tk("Waiting for approval"),
  requested: tk("Requested"),
  processing: tk("On its way"),
  partial: tk("Partly available"),
  available: tk("In library"),
};

/** English, marked with tk(): show with t(label). */
export const statusLabel: Record<MediaRequest["status"], string> = {
  pending: tk("Waiting for approval"),
  approved: tk("Approved"),
  declined: tk("Declined"),
  failed: tk("Failed"),
  available: tk("Available"),
};
