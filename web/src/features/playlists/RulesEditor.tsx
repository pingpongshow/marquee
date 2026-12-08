import { Plus, X } from "lucide-react";
import type { SmartRules } from "@/api/types";
import { Button, Input, Select } from "@/components/ui";
import { t, tk, tr } from "@/i18n";

type Condition = SmartRules["conditions"][number];

const fields: { value: Condition["field"]; label: string; numeric?: boolean; hint?: string }[] = [
  { value: "genre", label: tk("Genre") },
  { value: "artist", label: tk("Artist") },
  { value: "album", label: tk("Album") },
  { value: "title", label: tk("Title") },
  { value: "year", label: tk("Year"), numeric: true },
  { value: "rating", label: tk("Rating (0–10)"), numeric: true, hint: tk("8 = 4 stars") },
  { value: "playCount", label: tk("Play count"), numeric: true },
  { value: "lastPlayedDays", label: tk("Days since played"), numeric: true },
  { value: "addedDays", label: tk("Days since added"), numeric: true },
  { value: "bpm", label: tk("Tempo (BPM)"), numeric: true },
  { value: "energy", label: tk("Energy (0 calm – 1 intense)"), numeric: true },
  { value: "key", label: tk("Key"), hint: tk("e.g. A minor") },
  { value: "durationSeconds", label: tk("Length (seconds)"), numeric: true },
];

const textOps: { value: Condition["op"]; label: string }[] = [
  { value: "is", label: tk("is") },
  { value: "isNot", label: tk("is not") },
  { value: "contains", label: tk("contains") },
  { value: "notContains", label: tk("doesn't contain") },
];
const numberOps: { value: Condition["op"]; label: string }[] = [
  { value: "is", label: tk("is") },
  { value: "gt", label: tk("is more than") },
  { value: "lt", label: tk("is less than") },
];

const sorts: { value: NonNullable<SmartRules["sort"]>; label: string }[] = [
  { value: "artist", label: tk("Artist") },
  { value: "random", label: tk("Random") },
  { value: "-added", label: tk("Recently added") },
  { value: "-lastPlayed", label: tk("Recently played") },
  { value: "-playCount", label: tk("Most played") },
  { value: "-rating", label: tk("Highest rated") },
  { value: "-year", label: tk("Newest") },
  { value: "year", label: tk("Oldest") },
  { value: "title", label: tk("Title") },
];

export const defaultRules: SmartRules = { match: "all", conditions: [{ field: "rating", op: "gt", value: "7" }], sort: "random", limit: 100 };

/** Builds a smart playlist's rules (MUSIC-8). */
export function RulesEditor({ value, onChange }: { value: SmartRules; onChange: (r: SmartRules) => void }) {
  const setCond = (i: number, patch: Partial<Condition>) =>
    onChange({ ...value, conditions: value.conditions.map((c, j) => (j === i ? { ...c, ...patch } : c)) });
  return (
    <div className="space-y-3">
      <div className="flex items-center gap-2 text-sm">
        {tr("Match <match></match> of these rules:", {
          match: () => (
            <div className="w-24">
              <Select aria-label={t("Match")} className="h-8" value={value.match} onChange={(e) => onChange({ ...value, match: e.target.value as SmartRules["match"] })}>
                <option value="all">{t("all")}</option>
                <option value="any">{t("any")}</option>
              </Select>
            </div>
          ),
        })}
      </div>
      {value.conditions.map((c, i) => {
        const f = fields.find((x) => x.value === c.field)!;
        const ops = f.numeric ? numberOps : textOps;
        return (
          <div key={i} className="flex flex-wrap items-center gap-2">
            <div className="w-44">
              <Select
                aria-label={t("Field")}
                className="h-9"
                value={c.field}
                onChange={(e) => {
                  const nf = fields.find((x) => x.value === e.target.value)!;
                  setCond(i, { field: nf.value, op: nf.numeric ? "gt" : "is", value: "" });
                }}
              >
                {fields.map((x) => (
                  <option key={x.value} value={x.value}>
                    {t(x.label)}
                  </option>
                ))}
              </Select>
            </div>
            <div className="w-40">
              <Select aria-label={t("Operator")} className="h-9" value={c.op} onChange={(e) => setCond(i, { op: e.target.value as Condition["op"] })}>
                {ops.map((o) => (
                  <option key={o.value} value={o.value}>
                    {t(o.label)}
                  </option>
                ))}
              </Select>
            </div>
            <div className="min-w-32 flex-1">
              <Input aria-label={t("Value")} className="h-9" inputMode={f.numeric ? "decimal" : "text"} placeholder={f.hint && t(f.hint)} value={c.value} onChange={(e) => setCond(i, { value: e.target.value })} />
            </div>
            <button
              type="button"
              onClick={() => onChange({ ...value, conditions: value.conditions.filter((_, j) => j !== i) })}
              disabled={value.conditions.length === 1}
              className="rounded p-1 text-muted hover:text-text disabled:opacity-30"
              aria-label={t("Remove rule")}
            >
              <X className="size-4" />
            </button>
          </div>
        );
      })}
      <Button size="sm" variant="ghost" onClick={() => onChange({ ...value, conditions: [...value.conditions, { field: "genre", op: "is", value: "" }] })} disabled={value.conditions.length >= 20}>
        <Plus className="size-4" /> {t("Add rule")}
      </Button>
      <div className="flex flex-wrap items-center gap-2 border-t border-border pt-3 text-sm">
        {tr("Order by <sort></sort> and keep at most <limit></limit> tracks", {
          sort: () => (
            <div className="w-44">
              <Select aria-label={t("Order by")} className="h-8" value={value.sort ?? "artist"} onChange={(e) => onChange({ ...value, sort: e.target.value as SmartRules["sort"] })}>
                {sorts.map((o) => (
                  <option key={o.value} value={o.value}>
                    {t(o.label)}
                  </option>
                ))}
              </Select>
            </div>
          ),
          limit: () => (
            <div className="w-24">
              <Input aria-label={t("Limit")} type="number" min={1} max={2000} className="h-8" value={value.limit ?? 100} onChange={(e) => onChange({ ...value, limit: Math.max(1, Math.min(2000, Number(e.target.value) || 100)) })} />
            </div>
          ),
        })}
      </div>
    </div>
  );
}

/** Rules are complete when every rule has a value. */
export const rulesValid = (r: SmartRules) => r.conditions.length > 0 && r.conditions.every((c) => c.value.trim() !== "");
