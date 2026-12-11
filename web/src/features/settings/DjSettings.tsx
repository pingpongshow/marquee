import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useState } from "react";
import { api, unwrap } from "@/api/client";
import { settingsQuery, useUpdateSettings } from "@/api/queries";
import { Alert, Button, Card, Toggle } from "@/components/ui";
import { t, tn } from "@/i18n";

/** Settings → Music → DJ app (DJ-1, DJ-4): DJm Studio, the DJ app for Mac (formerly Marquee DJ). Off by default; saved on its own. */
export function DjSettings() {
  const qc = useQueryClient();
  const settings = useQuery(settingsQuery);
  const save = useUpdateSettings();
  const on = !!settings.data?.dj?.enabled;
  const [showUnsupported, setShowUnsupported] = useState(false);
  const status = useQuery({
    queryKey: ["dj", "status"],
    queryFn: () => unwrap(api.GET("/dj/status")),
    refetchInterval: (q) => (q.state.data?.running ? 5000 : 60_000),
  });
  const unsupported = useQuery({
    queryKey: ["dj", "unsupported"],
    queryFn: () => unwrap(api.GET("/dj/tracks", { params: { query: { playable: false, sort: "artist", limit: 200 } } })),
    enabled: on && showUnsupported,
  });
  const remove = useMutation({
    mutationFn: (cues: boolean) => unwrap(api.DELETE("/dj/data", { params: { query: { analysis: !cues, cues } } })),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["dj"] }),
  });
  const st = status.data;
  const left = st ? Math.max(0, st.total - st.analyzed - (st.failed ?? 0)) : 0;
  return (
    <Card
      title={t("DJ app")}
      description={t(
        "Lets people mix this server's music in the DJm Studio app for Mac. Off by default. While it's on, the server works out each track's beat grid, key, energy and mix points on Soundprint and keeps them in its database; music files are never changed or converted. Admins can always use it; give others permission in Users.",
      )}
    >
      <Toggle
        label={t("Turn on the DJ app")}
        help={t("Analysing a large library takes a while: it runs in the maintenance window and after scans, newest tracks first, and tracks people load in the app go first.")}
        checked={on}
        onChange={(v) => save.mutate({ dj: { enabled: v } }, { onSuccess: () => qc.invalidateQueries({ queryKey: ["dj"] }) })}
      />
      {on && st && !st.soundprintAvailable && (
        <Alert tone="info">{t("Soundprint isn't running or doesn't offer DJ analysis yet, so tracks wait to be analysed. Update the Soundprint container and turn on Soundprint analysis above.")}</Alert>
      )}
      {st && (on || st.analyzed > 0) && (
        <div className="space-y-1 rounded-lg bg-surface-2 p-4 text-sm" data-testid="dj-status">
          <div>
            {tn("{analyzed} of {count} track analysed", "{analyzed} of {count} tracks analysed", st.total, { analyzed: st.analyzed })}
            {left > 0 && ` · ${tn("{count} to go", "{count} to go", left)}`}
            {st.running && st.runTotal ? ` · ${t("Analysing now ({done} of {total})", { done: st.progress ?? 0, total: st.runTotal })}` : ""}
          </div>
          {(st.failed ?? 0) > 0 && <div className="text-muted">{tn("{count} track couldn't be read", "{count} tracks couldn't be read", st.failed ?? 0)}</div>}
          {(st.unsupported ?? 0) > 0 && (
            <div className="text-muted">
              {tn(
                "{count} track is in a format the app can't play (it's listed, flagged, and never converted).",
                "{count} tracks are in formats the app can't play (they're listed, flagged, and never converted).",
                st.unsupported ?? 0,
              )}{" "}
              {on && (
                <button type="button" className="underline" onClick={() => setShowUnsupported((v) => !v)}>
                  {showUnsupported ? t("Hide") : t("Show")}
                </button>
              )}
            </div>
          )}
          {showUnsupported && unsupported.data && (
            <ul className="mt-2 max-h-64 space-y-0.5 overflow-auto text-muted" data-testid="dj-unsupported">
              {unsupported.data.items.map((tr) => (
                <li key={tr.id}>
                  {tr.artist} – {tr.title} <span className="text-xs">({tr.format})</span>
                </li>
              ))}
            </ul>
          )}
        </div>
      )}
      {(save.error || remove.error) && <Alert tone="error">{(save.error ?? remove.error)?.message}</Alert>}
      {st && (st.analyzed > 0 || (st.failed ?? 0) > 0) && (
        <div className="flex flex-wrap gap-2">
          <Button
            size="sm"
            variant="secondary"
            loading={remove.isPending && remove.variables === false}
            onClick={() => window.confirm(t("Delete every track's DJ analysis? It's worked out again while the DJ app is on. People's cues and loops are kept.")) && remove.mutate(false)}
          >
            {t("Delete DJ analysis")}
          </Button>
          <Button
            size="sm"
            variant="danger"
            loading={remove.isPending && remove.variables === true}
            onClick={() => window.confirm(t("Delete everyone's hot cues, loops and beat grid nudges? They can't be restored.")) && remove.mutate(true)}
          >
            {t("Delete everyone's cues")}
          </Button>
        </div>
      )}
    </Card>
  );
}
