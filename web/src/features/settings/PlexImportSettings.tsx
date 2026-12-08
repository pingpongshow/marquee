import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { ArrowRight, CheckCircle2, Download, RefreshCw } from "lucide-react";
import { useEffect, useRef, useState } from "react";
import { api, unwrap } from "@/api/client";
import { usersQuery } from "@/api/queries";
import type { components } from "@/api/schema.gen";
import { Alert, Button, Card, Input, Select, Spinner, Toggle } from "@/components/ui";
import { locale, t, tn, tr } from "@/i18n";
import { PlexSyncSettings, syncQuery } from "./PlexSyncSettings";

type S = components["schemas"];
type Preview = S["PlexImportPreview"];
type Choice = S["PlexAccountChoice"];
type Include = Required<S["PlexImportInclude"]>;
type Report = S["PlexImportReport"];

const statusQuery = {
  queryKey: ["plex-import"],
  queryFn: () => unwrap(api.GET("/plex-import")),
};

function pct(a: number, b: number) {
  return b ? `${Math.round((a / b) * 100)}%` : "–";
}

function ReportView({ r }: { r: Report }) {
  const rows: [string, string][] = [
    [t("Files paired"), t("{matched} of {total}", { matched: r.matchedFiles, total: r.files })],
    [t("Users"), t("{linked} linked, {created} created", { linked: r.usersLinked, created: r.usersCreated })],
    [t("Watched / resume points"), r.watchStateItems.toLocaleString(locale())],
    [t("Ratings"), r.ratings.toLocaleString(locale())],
    [
      t("Play history"),
      r.historySkipped
        ? t("{imported} imported, {skipped} already present", { imported: r.historyImported, skipped: r.historySkipped })
        : t("{imported} imported", { imported: r.historyImported }),
    ],
    [t("Matches"), t("{agreed} agreed, {applied} taken from Plex, {kept} kept Marquee's", { agreed: r.matchesAgreed, applied: r.matchesApplied, kept: r.matchesKept.length })],
    [t("Chosen artwork"), r.artworkMissing ? t("{copied} copied, {missing} not found", { copied: r.artwork, missing: r.artworkMissing }) : t("{copied} copied", { copied: r.artwork })],
    [t("Intro & credits markers"), r.markers.toLocaleString(locale())],
    [
      t("Playlists"),
      r.playlistItemsMissing
        ? tn("{playlists} ({count} item, {missing} not in your library)", "{playlists} ({count} items, {missing} not in your library)", r.playlistItems, { playlists: r.playlists, missing: r.playlistItemsMissing })
        : tn("{playlists} ({count} item)", "{playlists} ({count} items)", r.playlistItems, { playlists: r.playlists }),
    ],
  ];
  return (
    <div className="space-y-4 text-sm">
      <dl className="grid grid-cols-[auto_1fr] gap-x-6 gap-y-1.5">
        {rows.map(([k, v]) => (
          <div key={k} className="contents">
            <dt className="text-muted">{k}</dt>
            <dd>{v}</dd>
          </div>
        ))}
      </dl>
      {r.usersCreated > 0 && <Alert tone="info">{t("New users sign in by choosing their profile on the home network. Add a PIN or password for them in Settings → Users if you like.")}</Alert>}
      {[
        [t("Kept Marquee's match (review with ⋯ → Fix match if Plex was right)"), r.matchesKept],
        [t("Not applied"), r.matchFailures],
        [t("Plex files not found in Marquee"), r.unmatchedSample],
        [t("Warnings"), r.warnings],
      ].map(([title, list]) =>
        (list as string[]).length ? (
          <details key={title as string} className="rounded-md bg-surface-2 px-3 py-2">
            <summary className="cursor-pointer">
              {title as string} ({(list as string[]).length})
            </summary>
            <ul className="mt-2 max-h-60 space-y-0.5 overflow-y-auto font-mono text-xs text-muted">
              {(list as string[]).map((x) => (
                <li key={x}>{x}</li>
              ))}
            </ul>
          </details>
        ) : null,
      )}
      <p className="text-xs text-faint">{t("Finished {date}. Running the import again updates everything without duplicating it.", { date: new Date(r.finishedAt).toLocaleString(locale()) })}</p>
    </div>
  );
}

/** Settings → Plex: two-way sync, then the one-time import. */
export function PlexImportSettings() {
  const qc = useQueryClient();
  const status = useQuery(syncQuery);
  const turn = useMutation({
    mutationFn: (on: boolean) => unwrap(api.PATCH("/plex-sync", { body: { on } })),
    onSuccess: (st) => qc.setQueryData(syncQuery.queryKey, st),
  });
  if (status.isPending) return <Spinner />;
  if (status.isError) return <Alert tone="error">{status.error.message}</Alert>;
  const on = status.data.settings.on;
  return (
    <div className="space-y-6">
      <Card>
        <Toggle
          label={t("Plex sync")}
          help={
            on
              ? t("Two-way sync and the Plex import are available below. Turn this off to stop syncing with Plex and hide its settings; what's set is kept.")
              : t("Off: Marquee doesn't sync with Plex, automatically or by hand. Turn it on to set up two-way sync or import from Plex.")
          }
          checked={turn.isPending ? !!turn.variables : on}
          onChange={(v) => turn.mutate(v)}
        />
        {turn.isError && <Alert tone="error">{turn.error.message}</Alert>}
      </Card>
      {on && (
        <>
          <PlexSyncSettings />
          <PlexImport />
        </>
      )}
    </div>
  );
}

function PlexImport() {
  const qc = useQueryClient();
  const status = useQuery({ ...statusQuery, refetchInterval: (q) => (q.state.data?.running ? 1500 : false) });
  const users = useQuery(usersQuery);
  const [preview, setPreview] = useState<Preview | null>(null);
  const [mappings, setMappings] = useState<S["PlexPathMapping"][]>([]);
  const [choices, setChoices] = useState<Record<number, Choice>>({});
  const [include, setInclude] = useState<Include>({ matches: true, watchState: true, history: true, playlists: true, markers: true, artwork: true });
  // An import that finishes may have added users and changed what two-way sync maps.
  const wasRunning = useRef(false);
  const running = !!status.data?.running;
  useEffect(() => {
    if (wasRunning.current && !running) {
      void qc.invalidateQueries({ queryKey: ["users"] });
      void qc.invalidateQueries({ queryKey: ["profiles"] });
      void qc.invalidateQueries({ queryKey: ["plex-sync"] });
    }
    wasRunning.current = running;
  }, [running, qc]);

  const check = useMutation({
    mutationFn: (m?: S["PlexPathMapping"][]) => unwrap(api.POST("/plex-import/preview", { body: m ? { pathMappings: m } : {} })),
    onSuccess: (pv) => {
      setPreview(pv);
      setMappings(pv.pathMappings);
      setChoices((prev) =>
        Object.fromEntries(
          pv.accounts.map((a) => [
            a.id,
            prev[a.id] ?? { plexId: a.id, action: a.suggestedAction, userId: a.suggestedUserId, username: a.suggestedUsername ?? a.name },
          ]),
        ),
      );
    },
  });
  const start = useMutation({
    mutationFn: () => unwrap(api.POST("/plex-import", { body: { pathMappings: mappings, accounts: Object.values(choices), include } })),
    onSuccess: (st) => qc.setQueryData(statusQuery.queryKey, st),
  });

  if (status.isPending) return <Spinner />;
  const st = status.data;
  if (!st?.available)
    return (
      <Card title={t("Plex database not found")}>
        <p className="text-sm text-muted">
          {tr("Mount your Plex data folder (the one containing <code>{folder}</code>) read-only at <code>{path}</code> in the Marquee container, then reload this page. Two-way sync above doesn't need it.", {
            code: (x) => <code className="text-text">{x}</code>,
            folder: "Library",
            path: "/plex",
          })}
        </p>
      </Card>
    );

  if (st.running)
    return (
      <Card title={t("Importing from Plex")}>
        <div className="space-y-2">
          <div className="text-sm">{st.progress?.step}…</div>
          <div className="h-1.5 overflow-hidden rounded-full bg-surface-3">
            <div
              className={st.progress?.total ? "h-full bg-accent transition-all" : "h-full w-1/3 animate-pulse bg-accent"}
              style={st.progress?.total ? { width: pct(st.progress.done, st.progress.total) } : undefined}
            />
          </div>
          <p className="text-xs text-faint">{t("You can leave this page; the import continues in the background.")}</p>
        </div>
      </Card>
    );

  return (
    <div className="space-y-6">
      {st.lastError && <Alert tone="error">{t("The last import failed: {error}", { error: st.lastError })}</Alert>}
      {st.lastReport && (
        <Card title={t("Last import")} description={t("From {path}", { path: st.databasePath })}>
          <ReportView r={st.lastReport} />
        </Card>
      )}

      <Card
        title={st.lastReport ? t("Import again") : t("Import from Plex")}
        description={t("A one-time import of watch status, resume points, ratings, play history, playlists, intro/credits markers, the posters you chose and Plex's matches. Plex itself is not changed. The folders and people you choose are kept for two-way sync.")}
        actions={
          <Button size="sm" variant={preview ? "ghost" : "primary"} onClick={() => check.mutate(undefined)} loading={check.isPending}>
            <RefreshCw className="size-4" /> {preview ? t("Re-check") : t("Check Plex library")}
          </Button>
        }
      >
        {check.isError && <Alert tone="error">{check.error.message}</Alert>}
        {check.isPending && <Spinner label={t("Reading a copy of the Plex database")} />}
        {!preview && !check.isPending && <p className="text-sm text-muted">{t("Marquee reads a copy of the Plex database and shows what it found before anything is imported.")}</p>}

        {preview && !check.isPending && (
          <div className="space-y-8">
            <section>
              <h3 className="mb-2 text-sm font-semibold">{t("1. Folders")}</h3>
              <p className="mb-3 text-sm text-muted">
                {t("{matched} of {total} Plex files ({percent}) were found in Marquee.", { matched: preview.matchedFiles, total: preview.files, percent: pct(preview.matchedFiles, preview.files) })}
              </p>
              <div className="space-y-2">
                {mappings.map((m, i) => {
                  const sec = preview.sections.find((s) => s.roots.includes(m.plexPath));
                  return (
                    <div key={i} className="grid grid-cols-[1fr_auto_1fr_5rem] items-center gap-2">
                      <Input aria-label={t("Plex folder")} value={m.plexPath} onChange={(e) => setMappings(mappings.map((x, j) => (j === i ? { ...x, plexPath: e.target.value } : x)))} />
                      <ArrowRight className="size-4 text-faint" aria-hidden />
                      <Input aria-label={t("Marquee folder")} value={m.marqueePath} onChange={(e) => setMappings(mappings.map((x, j) => (j === i ? { ...x, marqueePath: e.target.value } : x)))} />
                      <span className="text-right text-xs text-muted" title={sec ? tn("{name}: {matched} of {count} file", "{name}: {matched} of {count} files", sec.files, { name: sec.name, matched: sec.matchedFiles }) : undefined}>
                        {sec ? pct(sec.matchedFiles, sec.files) : ""}
                      </span>
                    </div>
                  );
                })}
              </div>
              <Button size="sm" variant="ghost" className="mt-2" onClick={() => check.mutate(mappings)}>
                {t("Re-check with these folders")}
              </Button>
            </section>

            <section>
              <h3 className="mb-2 text-sm font-semibold">{t("2. People")}</h3>
              <ul className="divide-y divide-border rounded-md border border-border">
                {preview.accounts.map((a) => {
                  const c = choices[a.id];
                  if (!c) return null;
                  const set = (patch: Partial<Choice>) => setChoices({ ...choices, [a.id]: { ...c, ...patch } });
                  return (
                    <li key={a.id} className="flex flex-wrap items-center gap-3 px-3 py-2.5">
                      <div className="min-w-40 flex-1">
                        <div className="text-sm font-medium">
                          {a.name} {a.isOwner && <span className="text-xs text-accent">{t("(Plex owner)")}</span>}
                        </div>
                        <div className="text-xs text-muted">
                          {tn("{count} watched", "{count} watched", a.watched)} · {tn("{count} in progress", "{count} in progress", a.inProgress)} · {tn("{count} play", "{count} plays", a.history)}
                          {a.playlists ? ` · ${tn("{count} playlist", "{count} playlists", a.playlists)}` : ""}
                        </div>
                      </div>
                      <Select aria-label={t("Action for {name}", { name: a.name })} className="h-8 w-36" value={c.action} onChange={(e) => set({ action: e.target.value as Choice["action"] })}>
                        <option value="link">{t("Link to user")}</option>
                        <option value="create">{t("Create user")}</option>
                        <option value="merge">{t("Merge into…")}</option>
                        <option value="skip">{t("Skip")}</option>
                      </Select>
                      {c.action === "link" && (
                        <Select aria-label={t("Marquee user")} className="h-8 w-44" value={c.userId ?? ""} onChange={(e) => set({ userId: Number(e.target.value) || undefined })}>
                          <option value="">{t("Choose…")}</option>
                          {users.data?.map((u) => (
                            <option key={u.id} value={u.id}>
                              {u.displayName}
                            </option>
                          ))}
                        </Select>
                      )}
                      {c.action === "create" && <Input aria-label={t("New username")} className="h-8 w-44" value={c.username ?? ""} onChange={(e) => set({ username: e.target.value })} />}
                      {c.action === "merge" && (
                        <Select aria-label={t("Merge into account")} className="h-8 w-44" value={c.mergeInto ?? ""} onChange={(e) => set({ mergeInto: Number(e.target.value) || undefined })}>
                          <option value="">{t("Choose account…")}</option>
                          {preview.accounts
                            .filter((o) => o.id !== a.id && (choices[o.id]?.action === "create" || choices[o.id]?.action === "link"))
                            .map((o) => (
                              <option key={o.id} value={o.id}>
                                {o.name}
                              </option>
                            ))}
                        </Select>
                      )}
                    </li>
                  );
                })}
              </ul>
            </section>

            <section>
              <h3 className="mb-2 text-sm font-semibold">{t("3. What to import")}</h3>
              <div className="grid gap-3 sm:grid-cols-2">
                {(
                  [
                    ["watchState", t("Watched status, resume points and ratings")],
                    ["history", t("Play history")],
                    ["playlists", t("Playlists")],
                    ["markers", t("Intro and credits markers")],
                    ["artwork", t("Posters you chose in Plex")],
                    ["matches", t("Plex's matches where they fit better")],
                  ] as [keyof Include, string][]
                ).map(([k, label]) => (
                  <Toggle key={k} label={label} checked={include[k]} onChange={(v) => setInclude({ ...include, [k]: v })} />
                ))}
              </div>
            </section>

            {start.isError && <Alert tone="error">{start.error.message}</Alert>}
            <div className="flex items-center justify-end gap-3">
              {st.lastReport && (
                <span className="flex items-center gap-1 text-xs text-muted">
                  <CheckCircle2 className="size-4 text-success" /> {t("Safe to repeat: nothing is duplicated")}
                </span>
              )}
              <Button variant="primary" onClick={() => start.mutate()} loading={start.isPending} disabled={!mappings.length}>
                <Download className="size-4" /> {t("Start import")}
              </Button>
            </div>
          </div>
        )}
      </Card>
    </div>
  );
}
