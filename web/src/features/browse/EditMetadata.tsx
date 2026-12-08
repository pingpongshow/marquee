import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { clsx } from "clsx";
import { Check, ImagePlus, Link2, Lock, RotateCcw, Unlock, X } from "lucide-react";
import { useRef, useState, type KeyboardEvent } from "react";
import { api, ApiError, imageUrl, session, unwrap } from "@/api/client";
import type { components } from "@/api/schema.gen";
import type { ItemDetail } from "@/api/types";
import { Alert, Button, Dialog, Field, Input, Spinner } from "@/components/ui";
import { t, tk, tr } from "@/i18n";

/**
 * The full metadata editor (META-13), like Plex's: General details, Tags (genres, and styles and
 * moods for music, countries for films and shows) and each kind of artwork. Edited details and
 * tag lists are locked so metadata refreshes leave them alone; a lock hands one back. Artwork
 * changes apply at once: one of the item's own, one of TMDB's alternatives, a link or an upload,
 * kept through refreshes until set back to automatic.
 */

type Edit = components["schemas"]["ItemEdit"];
type LockField = NonNullable<Edit["unlock"]>[number];
type ArtworkKind = components["schemas"]["ArtworkKind"];
type ArtworkOption = components["schemas"]["ArtworkOption"];

type TextField = { key: LockField; label: string; multiline?: boolean; type?: string; placeholder?: string };

const isMusic = (t: ItemDetail["type"]) => t === "artist" || t === "album" || t === "track";

/** The details each kind of item has. */
function generalFields(item: ItemDetail): TextField[] {
  const type = item.type;
  const title: TextField = { key: "title", label: type === "artist" ? t("Name") : t("Title") };
  const sort: TextField = { key: "sortTitle", label: type === "artist" ? t("Sort name") : t("Sort title"), placeholder: t("Automatic") };
  const summary: TextField = { key: "summary", label: type === "artist" ? t("Biography") : t("Summary"), multiline: true };
  const date: TextField = { key: "originallyAvailableAt", label: type === "episode" ? t("Air date") : t("Release date"), type: "date" };
  switch (type) {
    case "track":
      return [title, { key: "index", label: t("Track number"), type: "number" }, { key: "artistCredit", label: t("Artist") }];
    case "album":
      return [title, sort, { key: "artistCredit", label: t("Album artist") }, date, { key: "studio", label: t("Record label") }, summary];
    case "artist":
      return [title, sort, summary];
    case "season":
      return [title, { key: "index", label: t("Season number"), type: "number" }, summary];
    case "episode":
      return [title, { key: "index", label: t("Episode number"), type: "number" }, date, { key: "contentRating", label: t("Content rating") }, summary];
    case "show":
      return [title, sort, { key: "originalTitle", label: t("Original title") }, date, { key: "contentRating", label: t("Content rating") },
        { key: "studio", label: t("Network") }, { key: "tagline", label: t("Tagline") }, summary];
    default:
      return [title, sort, { key: "originalTitle", label: t("Original title") }, date, { key: "contentRating", label: t("Content rating") },
        { key: "studio", label: t("Studio") }, { key: "tagline", label: t("Tagline") }, summary];
  }
}

type TagKey = "genres" | "styles" | "moods" | "countries";

function tagFields(item: ItemDetail): { key: TagKey; label: string; placeholder: string }[] {
  const type = item.type;
  const genres = { key: "genres", label: t("Genres"), placeholder: t("Add genres…") } as const;
  const moods = { key: "moods", label: t("Moods"), placeholder: t("Add moods…") } as const;
  if (type === "season" || type === "episode") return [];
  if (isMusic(type)) return type === "track" ? [genres, moods] : [
    genres, { key: "styles", label: t("Styles"), placeholder: t("Add styles…") }, moods];
  return [genres, { key: "countries", label: t("Countries"), placeholder: t("Add countries…") }];
}

type ArtworkTab = { kind: ArtworkKind; label: string; none: string };

function artworkTabs(item: ItemDetail): ArtworkTab[] {
  const poster: ArtworkTab = { kind: "poster", label: t("Poster"), none: t("No poster to choose from yet. Upload one, or paste a link.") };
  const background: ArtworkTab = { kind: "backdrop", label: t("Background"), none: t("No background to choose from yet. Upload one, or paste a link.") };
  switch (item.type) {
    case "album":
      return [{ kind: "poster", label: t("Cover"), none: t("No cover to choose from yet. Upload one, or paste a link.") }];
    case "track":
      return [];
    case "artist":
      return [{ kind: "poster", label: t("Picture"), none: t("No picture to choose from yet. Upload one, or paste a link.") }, background];
    case "episode":
      return [{ kind: "thumb", label: t("Thumbnail"), none: t("No thumbnail to choose from yet. Upload one, or paste a link.") }];
    case "season":
      return [poster];
    case "collection":
      return [poster, background];
    default:
      return [poster, background, { kind: "logo", label: t("Logo"), none: t("No logo to choose from yet. Upload one, or paste a link.") }];
  }
}

function currentText(item: ItemDetail, key: LockField): string {
  const it = item as Record<string, unknown>;
  switch (key) {
    case "sortTitle":
      return "";
    case "index":
      return item.index != null ? String(item.index) : "";
    case "originallyAvailableAt":
      return item.originallyAvailableAt ?? "";
    case "summary":
      return item.summary ?? "";
    default:
      return (it[key] as string | undefined) ?? "";
  }
}

function useItemUpdated() {
  const qc = useQueryClient();
  return (item: ItemDetail) => {
    qc.setQueryData(["items", item.id], item);
    qc.invalidateQueries({ queryKey: ["items"] });
    qc.invalidateQueries({ queryKey: ["libraries"] });
    qc.invalidateQueries({ queryKey: ["hubs"] });
  };
}

export function EditMetadataDialog({ item, onClose }: { item: ItemDetail; onClose: () => void }) {
  const updated = useItemUpdated();
  const fields = generalFields(item);
  const tags = tagFields(item);
  const art = artworkTabs(item);
  const tabs = [
    { id: "general", label: t("General") },
    ...(tags.length ? [{ id: "tags", label: t("Tags") }] : []),
    ...art.map((a) => ({ id: a.kind, label: a.label })),
  ];
  const [tab, setTab] = useState("general");
  const [values, setValues] = useState<Partial<Record<LockField, string>>>({});
  const [tagValues, setTagValues] = useState<Partial<Record<TagKey, string[]>>>({});
  const [unlock, setUnlock] = useState<LockField[]>([]);
  const locked = new Set(item.lockedFields);
  const save = useMutation({
    mutationFn: (body: Edit) => unwrap(api.PATCH("/items/{itemId}/metadata", { params: { path: { itemId: item.id } }, body })),
    onSuccess: (it) => {
      updated(it);
      onClose();
    },
  });
  const submit = () => {
    const body: Edit = { unlock: unlock.length ? unlock : undefined };
    const b = body as Record<string, unknown>;
    for (const [k, v] of Object.entries(values)) {
      // A number or date can't be sent empty (the server refuses the whole save): leave it out.
      if (k === "index") b[k] = v === "" ? undefined : Number(v);
      else if (k === "originallyAvailableAt" && v === "") continue;
      else b[k] = v;
    }
    for (const [k, v] of Object.entries(tagValues)) b[k] = v;
    save.mutate(body);
  };
  const dirty = Object.keys(values).length > 0 || Object.keys(tagValues).length > 0 || unlock.length > 0;
  const lockButton = (key: LockField, label: string, edited: boolean, drop: () => void) => {
    const isLocked = (locked.has(key) || edited) && !unlock.includes(key);
    return (
      <button
        type="button"
        disabled={!isLocked}
        onClick={() => {
          drop();
          setUnlock([...unlock, key]);
        }}
        title={isLocked ? t("Locked: metadata refreshes leave it alone. Click to hand it back.") : t("Not locked")}
        aria-label={isLocked ? t("Unlock {field}", { field: label }) : t("{field} not locked", { field: label })}
        className={isLocked ? "shrink-0 self-start rounded p-2 text-accent hover:bg-surface-2" : "shrink-0 self-start p-2 text-faint"}
      >
        {isLocked ? <Lock className="size-4" /> : <Unlock className="size-4" />}
      </button>
    );
  };
  const onArtTab = art.some((a) => a.kind === tab);
  return (
    <Dialog
      open
      wide
      onClose={onClose}
      title={t("Edit {title}", { title: item.title })}
      footer={
        onArtTab ? (
          <Button variant="ghost" onClick={onClose}>
            {t("Done")}
          </Button>
        ) : (
          <>
            <Button variant="ghost" onClick={onClose}>
              {t("Cancel")}
            </Button>
            <Button variant="primary" disabled={!dirty} loading={save.isPending} onClick={submit}>
              {t("Save")}
            </Button>
          </>
        )
      }
    >
      <div className="mb-5 flex flex-wrap rounded-md bg-surface-2 p-0.5 text-sm" role="tablist" aria-label={t("Edit")}>
        {tabs.map((tb) => (
          <button
            key={tb.id}
            role="tab"
            type="button"
            aria-selected={tab === tb.id}
            onClick={() => setTab(tb.id)}
            className={clsx("rounded px-3 py-1", tab === tb.id ? "bg-surface-3 text-text" : "text-muted hover:text-text")}
          >
            {tb.label}
          </button>
        ))}
      </div>
      {save.isError && (
        <div className="mb-4">
          <Alert tone="error">{save.error.message}</Alert>
        </div>
      )}
      {tab === "general" && (
        <>
          <p className="mb-4 text-sm text-muted">
            {tr("Edited details are locked <lock></lock> so metadata refreshes won't change them. Click a lock to hand one back.", { lock: () => <Lock className="inline size-3.5" /> })}
          </p>
          <div className="space-y-4">
            {fields.map((f) => (
              <Field key={f.key} label={f.label}>
                {(id) => (
                  <div className="flex gap-2">
                    {f.multiline ? (
                      <textarea
                        id={id}
                        rows={6}
                        className="w-full rounded-md border border-border bg-surface-2 px-3 py-2 text-sm focus:border-accent focus:outline-none"
                        value={values[f.key] ?? currentText(item, f.key)}
                        onChange={(e) => setValues({ ...values, [f.key]: e.target.value })}
                      />
                    ) : (
                      <Input
                        id={id}
                        type={f.type}
                        min={f.type === "number" ? 0 : undefined}
                        value={values[f.key] ?? currentText(item, f.key)}
                        placeholder={f.placeholder}
                        onChange={(e) => setValues({ ...values, [f.key]: e.target.value })}
                      />
                    )}
                    {lockButton(f.key, f.label, f.key in values, () => {
                      const { [f.key]: _drop, ...rest } = values;
                      void _drop;
                      setValues(rest);
                    })}
                  </div>
                )}
              </Field>
            ))}
          </div>
        </>
      )}
      {tab === "tags" && (
        <>
          <p className="mb-4 text-sm text-muted">{t("Type and press Enter to add; edited lists are locked like details.")}</p>
          <div className="space-y-5">
            {tags.map((tg) => (
              <Field key={tg.key} label={tg.label}>
                {() => (
                  <div className="flex gap-2">
                    <TagInput
                      label={tg.label}
                      placeholder={tg.placeholder}
                      values={tagValues[tg.key] ?? (item[tg.key] as string[] | undefined) ?? []}
                      onChange={(v) => setTagValues({ ...tagValues, [tg.key]: v })}
                    />
                    {lockButton(tg.key, tg.label, tg.key in tagValues, () => {
                      const { [tg.key]: _drop, ...rest } = tagValues;
                      void _drop;
                      setTagValues(rest);
                    })}
                  </div>
                )}
              </Field>
            ))}
          </div>
        </>
      )}
      {art.map((a) => tab === a.kind && <ArtworkPicker key={a.kind} item={item} kind={a.kind} label={a.label} none={a.none} onChanged={updated} />)}
    </Dialog>
  );
}

/** A list of tags as removable chips, with a box to add more. */
function TagInput({ label, placeholder, values, onChange }: { label: string; placeholder: string; values: string[]; onChange: (v: string[]) => void }) {
  const [draft, setDraft] = useState("");
  const add = () => {
    const v = draft.trim();
    if (v && !values.some((x) => x.toLowerCase() === v.toLowerCase())) onChange([...values, v]);
    setDraft("");
  };
  const onKey = (e: KeyboardEvent<HTMLInputElement>) => {
    if (e.key === "Enter" || e.key === ",") {
      e.preventDefault();
      add();
    } else if (e.key === "Backspace" && !draft && values.length) {
      onChange(values.slice(0, -1));
    }
  };
  return (
    <div className="flex min-h-10 w-full flex-wrap items-center gap-1.5 rounded-md border border-border bg-surface-2 px-2 py-1.5 focus-within:border-accent">
      {values.map((v) => (
        <span key={v} className="flex items-center gap-1 rounded bg-surface-3 px-2 py-0.5 text-sm">
          {v}
          <button type="button" aria-label={t("Remove {tag}", { tag: v })} className="text-muted hover:text-text" onClick={() => onChange(values.filter((x) => x !== v))}>
            <X className="size-3.5" />
          </button>
        </span>
      ))}
      <input
        aria-label={t("Add to {field}", { field: label })}
        className="min-w-32 flex-1 bg-transparent px-1 text-sm outline-none"
        value={draft}
        placeholder={values.length ? "" : placeholder}
        onChange={(e) => setDraft(e.target.value)}
        onKeyDown={onKey}
        onBlur={add}
      />
    </div>
  );
}

async function uploadArtwork(itemId: number, kind: ArtworkKind, file: File): Promise<ItemDetail> {
  const res = await fetch(`/api/v1/items/${itemId}/artwork/${kind}`, {
    method: "POST",
    body: file,
    headers: { Authorization: `Bearer ${session.token}`, "Content-Type": file.type || "application/octet-stream" },
  });
  const data = await res.json().catch(() => ({}));
  if (!res.ok) throw new ApiError(res.status, data.code ?? "error", data.message ?? res.statusText);
  return data as ItemDetail;
}

const sourceLabel: Record<string, string> = {
  local: tk("From your files"), embedded: tk("In the file"), tmdb: "TMDB", deezer: "Deezer", fanart: "Fanart", plex: tk("From Plex"),
  upload: tk("Uploaded"), chosen: tk("Chosen"), generated: tk("From the video"), frame: tk("From the video"),
};
const sourceName = (source: string) => (sourceLabel[source] ? t(sourceLabel[source]) : source);

/** One kind of artwork: every option to click, an upload, a link, and back to automatic. */
function ArtworkPicker({ item, kind, label, none, onChanged }: { item: ItemDetail; kind: ArtworkKind; label: string; none: string; onChanged: (it: ItemDetail) => void }) {
  const qc = useQueryClient();
  const file = useRef<HTMLInputElement>(null);
  const [link, setLink] = useState("");
  const options = useQuery({
    queryKey: ["items", item.id, "artwork", kind],
    queryFn: () => unwrap(api.GET("/items/{itemId}/artwork", { params: { path: { itemId: item.id }, query: { kind } } })),
  });
  const done = (it: ItemDetail) => {
    onChanged(it);
    qc.invalidateQueries({ queryKey: ["items", item.id, "artwork", kind] });
  };
  const choose = useMutation({
    mutationFn: (body: components["schemas"]["ArtworkChoice"]) =>
      unwrap(api.PUT("/items/{itemId}/artwork/{kind}", { params: { path: { itemId: item.id, kind } }, body })),
    onSuccess: (it) => {
      setLink("");
      done(it);
    },
  });
  const upload = useMutation({ mutationFn: (f: File) => uploadArtwork(item.id, kind, f), onSuccess: done });
  const reset = useMutation({
    mutationFn: () => unwrap(api.DELETE("/items/{itemId}/artwork/{kind}", { params: { path: { itemId: item.id, kind } } })),
    onSuccess: done,
  });
  const busy = choose.isPending || upload.isPending || reset.isPending;
  const error = choose.error ?? upload.error ?? reset.error;
  const wide = kind === "backdrop" || kind === "thumb";
  const logo = kind === "logo";
  const square = kind === "poster" && (item.type === "album" || item.type === "artist");
  const list = options.data ?? [];
  const custom = list.some((o) => o.selected && (o.source === "upload" || o.source === "chosen"));
  return (
    <div className="space-y-4">
      <div className="flex flex-wrap items-center gap-2">
        <input
          ref={file}
          type="file"
          accept="image/jpeg,image/png,image/webp"
          className="hidden"
          onChange={(e) => {
            const f = e.target.files?.[0];
            if (f) upload.mutate(f);
            e.target.value = "";
          }}
        />
        <Button size="sm" onClick={() => file.current?.click()} loading={upload.isPending} disabled={busy}>
          <ImagePlus className="size-4" /> {t("Upload")}
        </Button>
        <form
          className="flex min-w-64 flex-1 gap-2"
          onSubmit={(e) => {
            e.preventDefault();
            if (link.trim()) choose.mutate({ url: link.trim() });
          }}
        >
          <Input aria-label={t("{artwork} image link", { artwork: label })} placeholder={t("Or paste an image link (https://…)")} value={link} onChange={(e) => setLink(e.target.value)} />
          <Button size="sm" type="submit" disabled={!link.trim() || busy}>
            <Link2 className="size-4" /> {t("Use")}
          </Button>
        </form>
        {custom && (
          <Button size="sm" variant="ghost" onClick={() => reset.mutate()} loading={reset.isPending} disabled={busy} title={t("Use the image from your files or the metadata agents again")}>
            <RotateCcw className="size-4" /> {t("Automatic")}
          </Button>
        )}
      </div>
      {error && <Alert tone="error">{error.message}</Alert>}
      {options.isPending ? (
        <Spinner />
      ) : list.length === 0 ? (
        <p className="text-sm text-muted">{none}</p>
      ) : (
        <ul
          className={clsx("grid gap-3", wide || logo ? "grid-cols-2 sm:grid-cols-3" : "grid-cols-3 sm:grid-cols-5")}
          aria-label={t("{artwork} options", { artwork: label })}
        >
          {list.map((o: ArtworkOption, i) => (
            <li key={o.id ?? o.url ?? i}>
              <button
                type="button"
                disabled={busy || o.selected}
                onClick={() => choose.mutate(o.id ? { artworkId: o.id } : { url: o.url })}
                className={clsx(
                  "group relative block w-full overflow-hidden rounded-md border-2 text-left",
                  o.selected ? "border-accent" : "border-transparent hover:border-border",
                )}
                aria-label={
                  o.selected
                    ? t("Current {artwork} ({source})", { artwork: label.toLowerCase(), source: sourceName(o.source) })
                    : t("Use this {artwork} ({source})", { artwork: label.toLowerCase(), source: sourceName(o.source) })
                }
              >
                <img
                  src={o.id ? imageUrl(o.id, wide || logo ? 320 : 180) : o.previewUrl}
                  alt=""
                  loading="lazy"
                  className={clsx(
                    "w-full bg-surface-2",
                    logo ? "aspect-[2/1] object-contain p-2" : wide ? "aspect-video object-cover" : square ? "aspect-square object-cover" : "aspect-[2/3] object-cover",
                  )}
                />
                {o.selected && (
                  <span className="absolute top-1.5 right-1.5 rounded-full bg-accent p-1 text-white">
                    <Check className="size-3.5" />
                  </span>
                )}
                <span className="block truncate px-1.5 py-1 text-xs text-muted">
                  {[sourceName(o.source), o.language?.toUpperCase(), o.width && o.height ? `${o.width}×${o.height}` : ""].filter(Boolean).join(" · ")}
                </span>
              </button>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}
