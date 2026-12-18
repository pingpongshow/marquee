import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { CheckCircle2, FolderX, Upload } from "lucide-react";
import { useRef, useState } from "react";
import { api, ApiError, unwrap } from "@/api/client";
import type { components } from "@/api/schema.gen";
import { Alert, Button, Spinner } from "@/components/ui";
import { locale, t, tn } from "@/i18n";
import { formatBytes } from "../browse/format";
import { exportParts, waitForRestart } from "../settings/TasksSettings";

type Preview = components["schemas"]["RestorePreview"];
const previewKey = ["setup", "restore"];

/** Uploads an export with progress (fetch can't report it), answering its preview. */
function upload(file: File, onProgress: (fraction: number) => void): Promise<Preview> {
  return new Promise((resolve, reject) => {
    const x = new XMLHttpRequest();
    x.open("PUT", "/api/v1/setup/restore");
    x.setRequestHeader("Content-Type", "application/octet-stream");
    x.setRequestHeader("Accept-Language", locale());
    x.upload.onprogress = (e) => e.lengthComputable && onProgress(e.loaded / e.total);
    x.onload = () => {
      let body: { code?: string; message?: string } | Preview | undefined;
      try {
        body = JSON.parse(x.responseText);
      } catch {
        body = undefined;
      }
      if (x.status === 200) resolve(body as Preview);
      else {
        const e = (body ?? {}) as { code?: string; message?: string };
        reject(new ApiError(x.status, e.code ?? "error", e.message ?? x.statusText));
      }
    };
    x.onerror = () => reject(new Error(t("The upload was interrupted.")));
    x.send(file);
  });
}

/** Restores an export of another Marquee server on this new one, instead of setting it up (ADM-3). */
export function RestoreExport({ onBack }: { onBack: () => void }) {
  const qc = useQueryClient();
  const input = useRef<HTMLInputElement>(null);
  const [progress, setProgress] = useState<number | null>(null);
  const [restarting, setRestarting] = useState<false | "waiting" | "stuck">(false);
  const preview = useQuery({
    queryKey: previewKey,
    queryFn: async () => {
      const r = await api.GET("/setup/restore");
      if (r.response.status === 404) return null;
      return unwrap(Promise.resolve(r));
    },
    retry: false,
  });
  const send = useMutation({
    mutationFn: (file: File) => upload(file, setProgress),
    onSuccess: (p) => qc.setQueryData(previewKey, p),
    onSettled: () => setProgress(null),
  });
  const cancel = useMutation({
    mutationFn: () => unwrap(api.DELETE("/setup/restore")),
    onSuccess: () => {
      send.reset();
      void qc.invalidateQueries({ queryKey: previewKey });
    },
  });
  const apply = useMutation({
    mutationFn: () => unwrap(api.POST("/setup/restore/apply")),
    onSuccess: () => {
      setRestarting("waiting");
      void waitForRestart().then((back) => !back && setRestarting("stuck"));
    },
  });

  if (restarting)
    return restarting === "waiting" ? (
      <Alert tone="info">{t("Restored. The server is restarting with the export; this page reloads when it's back, and you sign in as before.")}</Alert>
    ) : (
      <Alert tone="error">{t("The server hasn't come back yet. Check that its container is running, then reload this page.")}</Alert>
    );

  const p = preview.data;
  const missing = p?.libraries.some((l) => l.folders.some((f) => !f.found)) ?? false;
  return (
    <div className="space-y-4">
      {preview.isPending && <Spinner />}
      {preview.isError && (
        <>
          <Alert tone="error">{preview.error.message}</Alert>
          <Button variant="ghost" onClick={() => cancel.mutate()} loading={cancel.isPending}>
            {t("Remove this file")}
          </Button>
        </>
      )}
      {preview.data === null && (
        <>
          <p className="text-sm text-muted">{t("Choose the export you downloaded from your old server (Settings → Scheduled Tasks → Export for a new server).")}</p>
          <input
            ref={input}
            type="file"
            accept=".zip,application/zip"
            className="hidden"
            onChange={(e) => {
              const f = e.target.files?.[0];
              if (f) send.mutate(f);
              e.target.value = "";
            }}
          />
          <Button variant="primary" className="w-full" loading={send.isPending} onClick={() => input.current?.click()}>
            <Upload className="size-4" /> {t("Choose export")}
          </Button>
          {progress !== null && (
            <div className="space-y-1">
              <div className="h-1.5 overflow-hidden rounded-full bg-surface-2">
                <div className="h-full bg-accent transition-[width]" style={{ width: `${Math.round(progress * 100)}%` }} />
              </div>
              <p className="text-xs text-muted">{progress < 1 ? t("Uploading… {percent}%", { percent: Math.round(progress * 100) }) : t("Checking the export…")}</p>
            </div>
          )}
          {send.isError && <Alert tone="error">{send.error.message}</Alert>}
          <p className="text-xs text-faint">{t("A large export uploads faster by hand: copy it into this server's config folder, keeping a name that starts with marquee-export, then look again.")}</p>
          <Button variant="ghost" size="sm" onClick={() => void preview.refetch()}>
            {t("Look again")}
          </Button>
        </>
      )}
      {p && (
        <>
          <div className="space-y-1 text-sm">
            <div className="font-medium">{p.serverName}</div>
            <div className="text-muted">
              {t("Exported {date} from Marquee {version}", { date: new Date(p.createdAt).toLocaleString(locale()), version: p.version })} · {formatBytes(p.size)}
            </div>
            <div className="text-muted">{p.parts.map((id) => t(exportParts[id].label)).join(", ")}</div>
            <div className="text-muted">{tn("{count} account; everyone signs in with their old password.", "{count} accounts; everyone signs in with their old password.", p.users)}</div>
          </div>
          {p.libraries.length > 0 && (
            <ul className="space-y-2 text-sm">
              {p.libraries.map((l) => (
                <li key={l.name}>
                  <div className="font-medium">{l.name}</div>
                  {l.folders.map((f) => (
                    <div key={f.path} className={f.found ? "flex items-center gap-1.5 text-muted" : "flex items-center gap-1.5 text-danger"}>
                      {f.found ? <CheckCircle2 className="size-3.5 shrink-0" aria-label={t("Found")} /> : <FolderX className="size-3.5 shrink-0" aria-label={t("Not found")} />}
                      <span className="break-all">{f.path}</span>
                    </div>
                  ))}
                </li>
              ))}
            </ul>
          )}
          {missing && (
            <Alert tone="error">
              {t("Some library folders aren't on this server. Map your media to the same paths in this container (in its Docker or Unraid settings), restart it and look again. Restored as it is, those libraries' titles show as missing, and the next scan removes them with their watch history.")}
            </Alert>
          )}
          {apply.isError && <Alert tone="error">{apply.error.message}</Alert>}
          <Button variant="primary" className="w-full" loading={apply.isPending} onClick={() => apply.mutate()}>
            {t("Restore")}
          </Button>
          {apply.isPending && <p className="text-xs text-muted">{t("Restoring… a large export takes a few minutes.")}</p>}
          <div className="flex justify-between">
            <Button variant="ghost" size="sm" onClick={() => void preview.refetch()} disabled={apply.isPending}>
              {t("Look again")}
            </Button>
            <Button variant="ghost" size="sm" onClick={() => cancel.mutate()} loading={cancel.isPending} disabled={apply.isPending}>
              {t("Remove this export")}
            </Button>
          </div>
        </>
      )}
      <button type="button" className="w-full text-center text-sm text-muted hover:text-text" onClick={onBack} disabled={apply.isPending}>
        {t("Set up a new server instead")}
      </button>
    </div>
  );
}
