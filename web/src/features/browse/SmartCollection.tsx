import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useNavigate } from "@tanstack/react-router";
import { useId, useState } from "react";
import { api, unwrap } from "@/api/client";
import type { ItemDetail, SmartCollectionRules } from "@/api/types";
import { Alert, Button, Dialog, Field, Input, Select, Toggle } from "@/components/ui";
import { t, tk, tn, tr } from "@/i18n";
import { sortOptions, type LibrarySort } from "./sorts";

/** Drops unset fields (empty text, NaN numbers, a zero limit) so the server stores only real rules. */
export function cleanRules(r: SmartCollectionRules): SmartCollectionRules {
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(r)) {
    if (v === undefined || v === null || v === "" || v === false) continue;
    if (typeof v === "number" && (!Number.isFinite(v) || v === 0)) continue;
    if (k === "sort" && v === "title") continue;
    out[k] = typeof v === "string" ? v.trim() : v;
  }
  return out as SmartCollectionRules;
}

// "By …" in a rules summary, per sort.
const sortedBy: Partial<Record<LibrarySort, string>> = {
  "-added": tk("By date added"),
  "-released": tk("By release date"),
  "-year": tk("By year (newest)"),
  year: tk("By year (oldest)"),
  "-rating": tk("By rating"),
  "-myRating": tk("By my rating"),
  "-favorited": tk("By date favourited"),
  "-viewed": tk("By last watched"),
  "-duration": tk("By duration"),
  random: tk("By random"),
};

/** Plain-language summary of a smart collection's rules, e.g. "Unwatched · Action · 1990s". */
export function describeRules(r: SmartCollectionRules) {
  const parts: string[] = [];
  if (r.watch) parts.push({ unwatched: t("Unwatched"), watched: t("Watched"), in_progress: t("In progress") }[r.watch]);
  if (r.genre) parts.push(r.genre);
  if (r.decade) parts.push(t("{decade}s", { decade: String(r.decade) }));
  if (r.yearFrom || r.yearTo) parts.push(`${r.yearFrom ?? "…"}–${r.yearTo ?? "…"}`);
  if (r.contentRating) parts.push(r.contentRating);
  if (r.resolution) parts.push(r.resolution === "4k" ? "4K" : r.resolution === "sd" ? "SD" : `${r.resolution}p`);
  if (r.hdr) parts.push("HDR");
  if (r.studio) parts.push(r.studio);
  if (r.minRating) parts.push(t("Rated {rating}+", { rating: r.minRating }));
  if (r.addedDays) parts.push(tn("Added in the last {count} day", "Added in the last {count} days", r.addedDays));
  if (r.personId) parts.push(t("Person #{id}", { id: String(r.personId) }));
  if (r.limit) parts.push(t("First {count}", { count: r.limit }));
  const sort = sortOptions.find((o) => o.value === (r.sort ?? "title"));
  const by = sort && sortedBy[sort.value];
  if (sort && sort.value !== "title" && by) parts.push(t(by));
  return parts.join(" · ") || allOf(r);
}

/** The summary of a smart collection with no rules. */
function allOf(r: SmartCollectionRules) {
  return r.itemType === "show" ? t("All shows") : t("All movies");
}

const num = (v: string) => (v === "" ? undefined : Number(v));

/** Every smart collection rule as a form (META-7). Genre and rating suggest the library's values. */
function RulesForm({ libraryId, value, onChange }: { libraryId: number; value: SmartCollectionRules; onChange: (r: SmartCollectionRules) => void }) {
  const set = (patch: Partial<SmartCollectionRules>) => onChange({ ...value, ...patch });
  const ids = useId();
  const filters = useQuery({
    queryKey: ["libraries", libraryId, "filters"],
    queryFn: () => unwrap(api.GET("/libraries/{libraryId}/filters", { params: { path: { libraryId } } })),
  });
  return (
    <div className="grid gap-4 sm:grid-cols-2">
      <Field label={t("Lists")}>
        {(id) => (
          <Select id={id} value={value.itemType} onChange={(e) => set({ itemType: e.target.value as SmartCollectionRules["itemType"] })}>
            <option value="movie">{t("Movies")}</option>
            <option value="show">{t("Shows")}</option>
          </Select>
        )}
      </Field>
      <Field label={t("Sort by")}>
        {(id) => (
          <Select id={id} value={value.sort ?? "title"} onChange={(e) => set({ sort: e.target.value })}>
            {sortOptions.filter((o) => !o.personal).map((o) => (
              <option key={o.value} value={o.value}>
                {t(o.label)}
              </option>
            ))}
          </Select>
        )}
      </Field>
      <Field label={t("Watched state")}>
        {(id) => (
          <Select id={id} value={value.watch ?? ""} onChange={(e) => set({ watch: (e.target.value || undefined) as SmartCollectionRules["watch"] })}>
            <option value="">{t("Watched or not")}</option>
            <option value="unwatched">{t("Unwatched")}</option>
            <option value="in_progress">{t("In progress")}</option>
            <option value="watched">{t("Watched")}</option>
          </Select>
        )}
      </Field>
      <Field label={t("Genre")}>
        {(id) => (
          <>
            <Input id={id} list={`${ids}-genres`} value={value.genre ?? ""} placeholder={t("Any genre")} onChange={(e) => set({ genre: e.target.value || undefined })} />
            <datalist id={`${ids}-genres`}>
              {filters.data?.genres.map((g) => <option key={g.value} value={g.value} />)}
            </datalist>
          </>
        )}
      </Field>
      <Field label={t("Decade")}>
        {(id) => (
          <Select id={id} value={value.decade ?? ""} onChange={(e) => set({ decade: num(e.target.value) })}>
            <option value="">{t("Any decade")}</option>
            {[...new Set([...(filters.data?.decades.map((d) => Number(d.value)) ?? []), ...(value.decade ? [value.decade] : [])])].map((d) => (
              <option key={d} value={d}>
                {t("{decade}s", { decade: String(d) })}
              </option>
            ))}
          </Select>
        )}
      </Field>
      <Field label={t("Content rating")}>
        {(id) => (
          <>
            <Input id={id} list={`${ids}-ratings`} value={value.contentRating ?? ""} placeholder={t("Any rating")} onChange={(e) => set({ contentRating: e.target.value || undefined })} />
            <datalist id={`${ids}-ratings`}>
              {filters.data?.contentRatings.map((r) => <option key={r.value} value={r.value} />)}
            </datalist>
          </>
        )}
      </Field>
      <Field label={t("Year from")}>
        {(id) => <Input id={id} type="number" min={1880} max={2100} value={value.yearFrom ?? ""} onChange={(e) => set({ yearFrom: num(e.target.value) })} />}
      </Field>
      <Field label={t("Year to")}>
        {(id) => <Input id={id} type="number" min={1880} max={2100} value={value.yearTo ?? ""} onChange={(e) => set({ yearTo: num(e.target.value) })} />}
      </Field>
      <Field label={t("Resolution")}>
        {(id) => (
          <Select id={id} value={value.resolution ?? ""} onChange={(e) => set({ resolution: (e.target.value || undefined) as SmartCollectionRules["resolution"] })}>
            <option value="">{t("Any resolution")}</option>
            <option value="4k">4K</option>
            <option value="1080">1080p</option>
            <option value="720">720p</option>
            <option value="sd">SD</option>
          </Select>
        )}
      </Field>
      <Field label={t("Minimum rating")} help={t("Audience, IMDb or critic rating, 0–10.")}>
        {(id) => <Input id={id} type="number" min={0} max={10} step={0.5} value={value.minRating ?? ""} onChange={(e) => set({ minRating: num(e.target.value) })} />}
      </Field>
      <Field label={t("Studio or network")}>
        {(id) => <Input id={id} value={value.studio ?? ""} onChange={(e) => set({ studio: e.target.value || undefined })} />}
      </Field>
      <Field label={t("Added in the last (days)")}>
        {(id) => <Input id={id} type="number" min={0} value={value.addedDays ?? ""} onChange={(e) => set({ addedDays: num(e.target.value) })} />}
      </Field>
      <Field label={t("Person (ID)")} help={t("In the cast or crew; the number in a person page's address.")}>
        {(id) => <Input id={id} type="number" min={1} value={value.personId ?? ""} onChange={(e) => set({ personId: num(e.target.value) })} />}
      </Field>
      <Field label={t("Limit")} help={t("At most this many; empty for all.")}>
        {(id) => <Input id={id} type="number" min={0} value={value.limit || ""} onChange={(e) => set({ limit: num(e.target.value) })} />}
      </Field>
      <div className="sm:col-span-2">
        <Toggle label={t("HDR only")} checked={!!value.hdr} onChange={(v) => set({ hdr: v || undefined })} />
      </div>
    </div>
  );
}

/** Admins save a library's current filters and sort as a smart collection (META-7). */
export function SaveSmartCollectionDialog({ libraryId, rules, onClose }: { libraryId: number; rules: SmartCollectionRules; onClose: () => void }) {
  const navigate = useNavigate();
  const qc = useQueryClient();
  const [title, setTitle] = useState(() => (describeRules(rules) === allOf(rules) ? "" : describeRules(rules)));
  const create = useMutation({
    mutationFn: () => unwrap(api.POST("/libraries/{libraryId}/smart-collections", { params: { path: { libraryId } }, body: { title: title.trim(), rules: cleanRules(rules) } })),
    onSuccess: (c) => {
      qc.invalidateQueries({ queryKey: ["libraries", libraryId] });
      navigate({ to: "/item/$itemId", params: { itemId: String(c.id) } });
    },
  });
  return (
    <Dialog
      open
      onClose={onClose}
      title={t("Save as smart collection")}
      footer={
        <>
          <Button variant="ghost" onClick={onClose}>
            {t("Cancel")}
          </Button>
          <Button variant="primary" form="smart-save" type="submit" disabled={!title.trim()} loading={create.isPending}>
            {t("Save")}
          </Button>
        </>
      }
    >
      <form
        id="smart-save"
        className="space-y-4"
        onSubmit={(e) => {
          e.preventDefault();
          if (title.trim()) create.mutate();
        }}
      >
        {create.isError && <Alert tone="error">{create.error.message}</Alert>}
        <Field label={t("Name")}>{(id) => <Input id={id} autoFocus maxLength={200} value={title} onChange={(e) => setTitle(e.target.value)} />}</Field>
        <p className="text-sm text-muted">
          {rules.itemType === "show"
            ? tr("Lists shows matching: <x>{rules}</x>. It stays up to date as the library changes.", { x: (s) => <span className="text-text">{s}</span>, rules: describeRules(rules) })
            : tr("Lists movies matching: <x>{rules}</x>. It stays up to date as the library changes.", { x: (s) => <span className="text-text">{s}</span>, rules: describeRules(rules) })}
        </p>
      </form>
    </Dialog>
  );
}

/** "Edit rules" on a smart collection's page (admins). */
export function SmartRulesDialog({ collection, onClose }: { collection: ItemDetail; onClose: () => void }) {
  const qc = useQueryClient();
  const [title, setTitle] = useState(collection.title);
  const [rules, setRules] = useState<SmartCollectionRules>(collection.smartRules ?? { itemType: "movie" });
  const save = useMutation({
    mutationFn: () =>
      unwrap(
        api.PUT("/collections/{collectionId}/rules", {
          params: { path: { collectionId: collection.id } },
          body: { title: title.trim() && title.trim() !== collection.title ? title.trim() : undefined, rules: cleanRules(rules) },
        }),
      ),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["items", collection.id] });
      onClose();
    },
  });
  return (
    <Dialog
      open
      wide
      onClose={onClose}
      title={t("Edit smart collection")}
      footer={
        <>
          <Button variant="ghost" onClick={onClose}>
            {t("Cancel")}
          </Button>
          <Button variant="primary" disabled={!title.trim()} loading={save.isPending} onClick={() => save.mutate()}>
            {t("Save rules")}
          </Button>
        </>
      }
    >
      <div className="space-y-5">
        {save.isError && <Alert tone="error">{save.error.message}</Alert>}
        <Field label={t("Name")}>{(id) => <Input id={id} maxLength={200} value={title} onChange={(e) => setTitle(e.target.value)} />}</Field>
        <RulesForm libraryId={collection.libraryId} value={rules} onChange={setRules} />
      </div>
    </Dialog>
  );
}
