import { ArrowDown, ArrowUp, Trash2 } from "lucide-react";
import type { EncoderKind, QualityRung } from "@/api/types";
import { Button, Card, Field, Input, Select, Spinner, Toggle } from "@/components/ui";
import { t, tk } from "@/i18n";
import { SaveBar } from "./SaveBar";
import { useSectionDraft } from "./useSectionDraft";

const encoderInfo: Record<EncoderKind, { label: string; help: string }> = {
  nvenc: { label: "NVIDIA NVENC", help: tk("GPU encoder. Fastest, handles many streams at once.") },
  qsv: { label: "Intel Quick Sync", help: tk("Intel integrated graphics. Used when the NVIDIA GPU is busy or unavailable.") },
  vaapi: { label: "VA-API", help: tk("AMD Radeon graphics, or Intel graphics through VA-API. Used when NVENC and Quick Sync are busy or unavailable.") },
  software: { label: tk("Software (CPU)"), help: tk("Always available. Slowest; used as the last resort.") },
};
const allEncoders: EncoderKind[] = ["nvenc", "qsv", "vaapi", "software"];

function move<T>(arr: T[], i: number, by: number): T[] {
  const out = [...arr];
  const j = i + by;
  if (j < 0 || j >= out.length) return out;
  [out[i], out[j]] = [out[j]!, out[i]!];
  return out;
}

export function TranscoderSettings() {
  // Keep the ladder sorted best-first so the server and UI agree on order.
  const s = useSectionDraft("transcoder", (d) => ({ ...d, remoteLadder: [...(d.remoteLadder ?? [])].sort((a, b) => b.videoKbps - a.videoKbps) }));
  if (!s.draft) return <Spinner />;
  const d = s.draft;
  const order = d.encoderOrder ?? [];
  const ladder = d.remoteLadder ?? [];
  const setLadder = (l: QualityRung[]) => s.update({ remoteLadder: l });

  return (
    <>
      <div className="space-y-6">
        <Card title={t("Hardware encoders")} description={t("Tried in this order. If one fails or is at capacity, the next is used automatically.")}>
          <ol className="space-y-2">
            {order.map((e, i) => (
              <li key={e} className="flex items-center gap-3 rounded-md border border-border bg-surface-2 px-3 py-2">
                <span className="w-5 text-center text-sm font-semibold text-accent">{i + 1}</span>
                <div className="flex-1">
                  <div className="text-sm font-medium">{t(encoderInfo[e].label)}</div>
                  <div className="text-xs text-muted">{t(encoderInfo[e].help)}</div>
                </div>
                <Button size="sm" variant="ghost" aria-label={t("Move {name} up", { name: t(encoderInfo[e].label) })} disabled={i === 0} onClick={() => s.update({ encoderOrder: move(order, i, -1) })}>
                  <ArrowUp className="size-4" />
                </Button>
                <Button size="sm" variant="ghost" aria-label={t("Move {name} down", { name: t(encoderInfo[e].label) })} disabled={i === order.length - 1} onClick={() => s.update({ encoderOrder: move(order, i, 1) })}>
                  <ArrowDown className="size-4" />
                </Button>
                <Button size="sm" variant="ghost" aria-label={t("Disable {name}", { name: t(encoderInfo[e].label) })} disabled={order.length === 1} onClick={() => s.update({ encoderOrder: order.filter((x) => x !== e) })}>
                  <Trash2 className="size-4" />
                </Button>
              </li>
            ))}
          </ol>
          {allEncoders.some((e) => !order.includes(e)) && (
            <div className="flex flex-wrap gap-2">
              {allEncoders
                .filter((e) => !order.includes(e))
                .map((e) => (
                  <Button key={e} size="sm" variant="ghost" onClick={() => s.update({ encoderOrder: [...order, e] })}>
                    + {t(encoderInfo[e].label)}
                  </Button>
                ))}
            </div>
          )}
        </Card>

        <Card title={t("Quality")}>
          <div className="grid gap-5 sm:grid-cols-2">
            <Field label={t("Encoder preset")} help={t("Quality uses more GPU/CPU time per stream.")}>
              {(id) => (
                <Select id={id} value={d.preset} onChange={(e) => s.update({ preset: e.target.value as typeof d.preset })}>
                  <option value="speed">{t("Prefer speed")}</option>
                  <option value="balanced">{t("Balanced")}</option>
                  <option value="quality">{t("Prefer quality")}</option>
                </Select>
              )}
            </Field>
            <Field label={t("Maximum simultaneous transcodes")} help={t("Further streams wait or fall back to lower quality.")}>
              {(id) => <Input id={id} type="number" min={1} value={d.maxConcurrentTranscodes ?? 1} onChange={(e) => s.update({ maxConcurrentTranscodes: Number(e.target.value) })} />}
            </Field>
            <Field label={t("NVIDIA encode sessions")} help={t("NVENC jobs that may run at once. Beyond this, new streams use Quick Sync or the CPU instead of failing. 0 = no limit.")}>
              {(id) => <Input id={id} type="number" min={0} max={64} value={d.nvencSessions ?? 8} onChange={(e) => s.update({ nvencSessions: Number(e.target.value) })} />}
            </Field>
          </div>
          <Toggle label={t("Use HEVC for remote streams")} help={t("About 40% less bandwidth at the same quality on devices that support it (all recent Apple devices).")} checked={!!d.preferHevcRemote} onChange={(v) => s.update({ preferHevcRemote: v })} />
          <Toggle label={t("HDR tone mapping")} help={t("Converts HDR to SDR when a device can’t display HDR, so colours aren’t washed out.")} checked={!!d.toneMapping} onChange={(v) => s.update({ toneMapping: v })} />
          <Field label={t("Transcode ahead (segments)")} help={t("How far ahead of the viewer the transcoder works before pausing. Each segment is 6 seconds.")}>
            {(id) => <Input id={id} type="number" min={2} value={d.throttleSegmentsAhead ?? 10} onChange={(e) => s.update({ throttleSegmentsAhead: Number(e.target.value) })} />}
          </Field>
        </Card>

        <Card title={t("Remote quality ladder")} description={t("Steps offered to remote devices. Marquee starts at the highest step the connection supports and moves between steps as bandwidth changes.")}>
          <div className="space-y-2">
            <div className="grid grid-cols-[minmax(4.5rem,1fr)_minmax(4rem,6rem)_minmax(4.5rem,7rem)_2.5rem] gap-2 px-1 text-xs font-medium text-faint">
              <span className="min-w-0 hyphens-auto break-words">{t("Label")}</span>
              <span className="min-w-0 hyphens-auto break-words">{t("Max height")}</span>
              <span className="min-w-0 hyphens-auto break-words">{t("Video kbps")}</span>
              <span />
            </div>
            {ladder.map((r, i) => (
              <div key={i} className="grid grid-cols-[minmax(4.5rem,1fr)_minmax(4rem,6rem)_minmax(4.5rem,7rem)_2.5rem] gap-2">
                <Input aria-label={t("Label")} value={r.label} onChange={(e) => setLadder(ladder.map((x, j) => (j === i ? { ...x, label: e.target.value } : x)))} />
                <Input aria-label={t("Max height")} type="number" min={144} value={r.maxHeight} onChange={(e) => setLadder(ladder.map((x, j) => (j === i ? { ...x, maxHeight: Number(e.target.value) } : x)))} />
                <Input aria-label={t("Video kbps")} type="number" min={100} value={r.videoKbps} onChange={(e) => setLadder(ladder.map((x, j) => (j === i ? { ...x, videoKbps: Number(e.target.value) } : x)))} />
                <Button variant="ghost" aria-label={t("Remove step")} onClick={() => setLadder(ladder.filter((_, j) => j !== i))}>
                  <Trash2 className="size-4" />
                </Button>
              </div>
            ))}
            <Button size="sm" variant="ghost" onClick={() => setLadder([...ladder, { label: t("New step"), maxHeight: 720, videoKbps: 3000 }])}>
              + {t("Add step")}
            </Button>
          </div>
        </Card>
      </div>
      <SaveBar dirty={s.dirty} saving={s.saving} error={s.error} savedAt={s.savedAt} onSave={s.save} onReset={s.reset} />
    </>
  );
}
