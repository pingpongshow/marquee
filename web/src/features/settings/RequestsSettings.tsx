import { useMutation, useQuery } from "@tanstack/react-query";
import { Check, X } from "lucide-react";
import { useState } from "react";
import { api, unwrap } from "@/api/client";
import { settingsQuery, useUpdateSettings } from "@/api/queries";
import {
  Alert,
  Badge,
  Button,
  Card,
  Dialog,
  Field,
  Input,
  Spinner,
} from "@/components/ui";
import {
  allRequestsQuery,
  type MediaRequest,
  statusLabel,
  useRequestAction,
} from "../requests/api";
import { locale, t, tn } from "@/i18n";
import { SaveBar } from "./SaveBar";

/** Requests (REQ-1): the Seerr connection, and approving what people ask for. */
export function RequestsSettings() {
  return (
    <div className="space-y-6">
      <Approvals />
      <Connection />
      <BazarrConnection />
    </div>
  );
}

function Connection() {
  const query = useQuery(settingsQuery);
  const save = useUpdateSettings();
  const saved = query.data?.integrations;
  const [url, setUrl] = useState<string | null>(null);
  const [key, setKey] = useState("");
  const [savedAt, setSavedAt] = useState<number | null>(null);
  const test = useMutation({
    mutationFn: () =>
      unwrap(
        api.POST("/requests/seerr/test", {
          body: { url: url ?? saved?.seerrUrl ?? "", apiKey: key || undefined },
        }),
      ),
  });
  if (query.isPending) return <Spinner />;
  const value = url ?? saved?.seerrUrl ?? "";
  const dirty = (url !== null && url !== (saved?.seerrUrl ?? "")) || key !== "";
  return (
    <Card
      title="Seerr"
      description={t("People search for movies and shows that aren't here and request them from any Marquee app. Each request waits for an admin's approval below, then goes to Seerr (which hands it to Radarr or Sonarr).")}
    >
      <div className="space-y-4">
        <Field
          label={t("Address")}
          help={t("For example http://192.168.1.20:5055. Leave empty to turn requests off.")}
        >
          {(id) => (
            <Input
              id={id}
              value={value}
              onChange={(e) => setUrl(e.target.value)}
              placeholder="http://192.168.1.20:5055"
            />
          )}
        </Field>
        <Field
          label={t("API key")}
          help={
            saved?.seerrApiKeySet
              ? t("Saved. Enter a new key to replace it.")
              : t("Seerr → Settings → General → API Key.")
          }
        >
          {(id) => (
            <Input
              id={id}
              type="password"
              autoComplete="off"
              value={key}
              onChange={(e) => setKey(e.target.value)}
              placeholder={saved?.seerrApiKeySet ? "••••••••" : ""}
            />
          )}
        </Field>
        <div className="flex items-center gap-3">
          <Button
            onClick={() => test.mutate()}
            disabled={!value || test.isPending}
          >
            {t("Test connection")}
          </Button>
          {test.data &&
            (test.data.ok ? (
              <span className="text-sm text-ok">
                {t("Connected to Seerr {version}", { version: test.data.version })}
              </span>
            ) : (
              <span className="text-sm text-danger">{test.data.error}</span>
            ))}
        </div>
        <p className="text-sm text-muted">
          {t("Who may request is set per person in Settings → Users.")}
        </p>
      </div>
      <SaveBar
        dirty={dirty}
        saving={save.isPending}
        error={save.error}
        savedAt={savedAt}
        onSave={() =>
          save.mutate(
            {
              integrations: { seerrUrl: value, seerrApiKey: key || undefined },
            },
            {
              onSuccess: () => {
                setUrl(null);
                setKey("");
                setSavedAt(Date.now());
              },
            },
          )
        }
        onReset={() => {
          setUrl(null);
          setKey("");
        }}
      />
    </Card>
  );
}

/** Bazarr (META-12): finds subtitles for movies and episodes, and powers Library Health's missing subtitles. */
function BazarrConnection() {
  const query = useQuery(settingsQuery);
  const save = useUpdateSettings();
  const saved = query.data?.integrations;
  const [url, setUrl] = useState<string | null>(null);
  const [key, setKey] = useState("");
  const [savedAt, setSavedAt] = useState<number | null>(null);
  if (query.isPending) return null;
  const value = url ?? saved?.bazarrUrl ?? "";
  const dirty =
    (url !== null && url !== (saved?.bazarrUrl ?? "")) || key !== "";
  return (
    <Card
      title="Bazarr"
      description={t("Download subtitles for movies and episodes through Bazarr, from the player's Find subtitles and from Library Health.")}
    >
      <div className="space-y-4">
        <Field
          label={t("Bazarr address")}
          help={t("For example http://192.168.1.20:6767. Leave empty to turn Bazarr off.")}
        >
          {(id) => (
            <Input
              id={id}
              value={value}
              onChange={(e) => setUrl(e.target.value)}
              placeholder="http://192.168.1.20:6767"
            />
          )}
        </Field>
        <Field
          label={t("Bazarr API key")}
          help={
            saved?.bazarrApiKeySet
              ? t("Set. Enter a new key to replace it.")
              : t("Bazarr → Settings → General → API Key.")
          }
        >
          {(id) => (
            <Input
              id={id}
              type="password"
              autoComplete="off"
              value={key}
              onChange={(e) => setKey(e.target.value)}
              placeholder={saved?.bazarrApiKeySet ? "••••••••" : ""}
            />
          )}
        </Field>
      </div>
      <SaveBar
        dirty={dirty}
        saving={save.isPending}
        error={save.error}
        savedAt={savedAt}
        onSave={() =>
          save.mutate(
            {
              integrations: {
                bazarrUrl: value,
                bazarrApiKey: key || undefined,
              },
            },
            {
              onSuccess: () => {
                setUrl(null);
                setKey("");
                setSavedAt(Date.now());
              },
            },
          )
        }
        onReset={() => {
          setUrl(null);
          setKey("");
        }}
      />
    </Card>
  );
}

function Approvals() {
  const list = useQuery(allRequestsQuery);
  const approve = useRequestAction((id: number) =>
    unwrap(
      api.POST("/requests/{requestId}/approve", {
        params: { path: { requestId: id } },
      }),
    ),
  );
  const decline = useRequestAction((v: { id: number; reason: string }) =>
    unwrap(
      api.POST("/requests/{requestId}/decline", {
        params: { path: { requestId: v.id } },
        body: { reason: v.reason || undefined },
      }),
    ),
  );
  const [declining, setDeclining] = useState<MediaRequest | null>(null);
  const [reason, setReason] = useState("");
  const [now] = useState(() => Date.now());
  if (list.isPending) return <Spinner />;
  const pending = list.data?.filter((r) => r.status === "pending") ?? [];
  // Recent requests: the 5 most recently decided in the last 10 days (the server deletes
  // finished ones after 10 days).
  const since = now - 10 * 24 * 3600 * 1000;
  const decidedAt = (r: MediaRequest) => Date.parse(r.decidedAt ?? r.createdAt);
  const decided = (list.data ?? [])
    .filter((r) => r.status !== "pending" && decidedAt(r) >= since)
    .sort((a, b) => decidedAt(b) - decidedAt(a))
    .slice(0, 5);
  return (
    <>
      <Card
        title={pending.length ? t("Waiting for approval ({count})", { count: pending.length }) : t("Waiting for approval")}
      >
        {pending.length === 0 && (
          <p className="text-sm text-muted">{t("Nothing to approve.")}</p>
        )}
        <ul className="divide-y divide-border">
          {pending.map((r) => (
            <li key={r.id} className="flex flex-wrap items-center gap-3 py-3">
              {r.posterUrl && (
                <img src={r.posterUrl} alt="" className="w-10 rounded" />
              )}
              <div className="min-w-0 flex-1">
                <div className="font-medium">
                  {r.title}{" "}
                  {r.year && <span className="text-faint">({r.year})</span>}
                </div>
                <div className="text-xs text-muted">
                  {r.userName} ·{" "}
                  {r.mediaType === "tv"
                    ? r.seasons.length
                      ? tn("Season {seasons}", "Seasons {seasons}", r.seasons.length, { seasons: r.seasons.join(", ") })
                      : t("All seasons")
                    : t("Movie")}{" "}
                  · {new Date(r.createdAt).toLocaleString(locale())}
                </div>
              </div>
              <Button
                size="sm"
                variant="primary"
                onClick={() => approve.mutate(r.id)}
                disabled={approve.isPending}
                aria-label={t("Approve {title}", { title: r.title })}
              >
                <Check className="size-4" /> {t("Approve")}
              </Button>
              <Button
                size="sm"
                variant="ghost"
                onClick={() => {
                  setReason("");
                  decline.reset();
                  setDeclining(r);
                }}
                aria-label={t("Decline {title}", { title: r.title })}
              >
                <X className="size-4" /> {t("Decline")}
              </Button>
            </li>
          ))}
        </ul>
        {approve.error && <Alert tone="error">{approve.error.message}</Alert>}
      </Card>
      {declining && (
        <Dialog
          open
          onClose={() => setDeclining(null)}
          title={t("Decline {title}?", { title: declining.title })}
          footer={
            <>
              <Button variant="ghost" onClick={() => setDeclining(null)}>
                {t("Cancel")}
              </Button>
              <Button
                variant="danger"
                loading={decline.isPending}
                onClick={() =>
                  decline.mutate(
                    { id: declining.id, reason },
                    { onSuccess: () => setDeclining(null) },
                  )
                }
              >
                {t("Decline")}
              </Button>
            </>
          }
        >
          <Field
            label={t("Reason (optional)")}
            help={t("{name} sees this with the request.", { name: declining.userName })}
          >
            {(id) => (
              <Input
                id={id}
                value={reason}
                onChange={(e) => setReason(e.target.value)}
                autoFocus
              />
            )}
          </Field>
          {decline.error && (
            <div className="mt-3">
              <Alert tone="error">{decline.error.message}</Alert>
            </div>
          )}
        </Dialog>
      )}
      {decided.length > 0 && (
        <Card title={t("Recent requests")}>
          <ul className="divide-y divide-border text-sm">
            {decided.map((r) => (
              <li key={r.id} className="flex items-center gap-3 py-2">
                <span className="min-w-0 flex-1 truncate">
                  {r.title} <span className="text-faint">· {r.userName}</span>
                  {r.reason && (
                    <span className="text-faint"> · {r.reason}</span>
                  )}
                </span>
                <Badge
                  tone={
                    r.status === "failed" || r.status === "declined"
                      ? "danger"
                      : "accent"
                  }
                >
                  {t(statusLabel[r.status])}
                </Badge>
              </li>
            ))}
          </ul>
        </Card>
      )}
    </>
  );
}
