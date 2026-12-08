import { useQuery } from "@tanstack/react-query";
import { useState } from "react";
import { api, unwrap } from "@/api/client";
import { settingsQuery, useUpdateSettings } from "@/api/queries";
import { Alert, Button, Card, Field, Input, Toggle } from "@/components/ui";
import { locale, t, tn, tr } from "@/i18n";

/** Settings → Music → In Town (MUSIC-27): the admin's own Ticketmaster key. Saved on its own. */
export function InTownSettings() {
  const settings = useQuery(settingsQuery);
  const save = useUpdateSettings();
  const cur = settings.data?.inTown;
  const [key, setKey] = useState("");
  const [enabled, setEnabled] = useState<boolean | null>(null);
  const [budget, setBudget] = useState<number | null>(null);
  const on = enabled ?? !!cur?.enabled;
  const keySet = !!cur?.ticketmasterKeySet;
  const dailyBudget = budget ?? cur?.dailyBudget ?? 2000;
  const status = useQuery({
    queryKey: ["in-town", "status"],
    queryFn: () => unwrap(api.GET("/music/in-town/status")),
    enabled: !!cur?.enabled,
    refetchInterval: (q) => (q.state.data?.running ? 5000 : 60_000),
  });
  const st = status.data;
  const dirty = key.trim() !== "" || (enabled !== null && enabled !== !!cur?.enabled) || (budget !== null && budget !== cur?.dailyBudget);
  const clean = () => {
    setKey("");
    setEnabled(null);
    setBudget(null);
    status.refetch();
  };
  return (
    <Card
      title={t("In Town")}
      description={tr(
        "Concerts for the people on this server: artists in their libraries on tour, and shows near them. Off by default. It needs a free key of your own: create an account on the <a>Ticketmaster Developer Portal</a> and enter its Consumer Key here.",
        {
          a: (s) => (
            <a className="underline" href="https://developer-acct.ticketmaster.com/user/register" target="_blank" rel="noreferrer">
              {s}
            </a>
          ),
        },
      )}
    >
      <Toggle
        label={t("Turn on In Town")}
        help={t("Sends Ticketmaster only artist names and ids, and the postcode or city people enter, never who they are. Shows are kept in a separate cache file, left out of backups, and turning this off deletes it.")}
        checked={on}
        onChange={setEnabled}
      />
      <div className="grid gap-4 sm:grid-cols-2">
        <Field label={t("Consumer Key")}>
          {(id) => <Input id={id} type="password" autoComplete="new-password" value={key} placeholder={keySet ? "••••••••" : ""} onChange={(e) => setKey(e.target.value)} />}
        </Field>
        <Field label={t("Background calls a day")} help={t("A free key allows 5,000 a day, so this leaves room for what people do.")}>
          {(id) => <Input id={id} type="number" min={100} max={4000} value={dailyBudget} onChange={(e) => setBudget(Number(e.target.value))} />}
        </Field>
      </div>
      {cur?.enabled && st && (
        <div className="space-y-1 rounded-lg bg-surface-2 p-4 text-sm" data-testid="in-town-status">
          <div>
            {tn("{checked} of {count} artist checked, {matched} matched", "{checked} of {count} artists checked, {matched} matched", st.artistsTotal, { checked: st.artistsChecked, matched: st.artistsMatched })} · {tn("{count} show stored", "{count} shows stored", st.showsCached)}
            {st.running ? ` · ${t("Looking up now")}` : ""}
          </div>
          <div className="text-muted">
            {st.lastSyncAt ? t("Last looked up {date}", { date: new Date(st.lastSyncAt).toLocaleString(locale()) }) : t("Not looked up yet")} · {tn("{count} call today", "{count} calls today", st.callsToday)}
            {st.quotaRemaining !== undefined && ` · ${tn("{count} left on the key", "{count} left on the key", st.quotaRemaining)}`}
          </div>
          {st.backoffUntil && <div className="text-muted">{t("Ticketmaster asked us to wait until {date}.", { date: new Date(st.backoffUntil).toLocaleString(locale()) })}</div>}
          {st.lastError && <div className="text-danger">{st.lastError}</div>}
        </div>
      )}
      {save.error && <Alert tone="error">{save.error.message}</Alert>}
      <div className="flex gap-2">
        <Button
          variant="primary"
          size="sm"
          disabled={!dirty}
          loading={save.isPending}
          onClick={() => save.mutate({ inTown: { enabled: on, dailyBudget, ...(key.trim() && { ticketmasterKey: key.trim() }) } }, { onSuccess: clean })}
        >
          {t("Save")}
        </Button>
        {keySet && !cur?.enabled && (
          <Button size="sm" variant="ghost" loading={save.isPending} onClick={() => save.mutate({ inTown: { ticketmasterKey: "" } }, { onSuccess: clean })}>
            {t("Remove key")}
          </Button>
        )}
      </div>
    </Card>
  );
}
