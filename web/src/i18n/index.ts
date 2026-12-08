import { createElement, Fragment, type ReactNode } from "react";

/**
 * The web app's text in the person's language (USER-24).
 *
 * The English text is the key: t("Save to library"). A catalog per language, shared with
 * the Android and Apple apps (i18n/<tag>.json at the top of the repository, see
 * scripts/i18n.mjs), maps it to the translation; English needs none, and text a catalog
 * lacks shows in English. {name} in the text is replaced by vars.name.
 *
 *   t("Saved to {folder}", { folder })
 *   tn("{count} episode", "{count} episodes", n)       // plurals; {count} is n
 *   tr("Read the <a>guide</a>.", { a: (s) => <a href="/guide">{s}</a> })   // inline elements
 *   tk("Recently added")   // marks text kept in a constant; show it with t(label)
 *   tc("theme group", "Seasons")   // the same English meaning something else; in a
 *                                  // constant, tk("theme group::Seasons") shown with t()
 *
 * Changing the language re-renders the whole app (see LanguageRoot), so t() can be called
 * anywhere, in components or not, without a hook.
 */

/** The languages the apps come in, by tag, with their own names for themselves. */
export const LANGUAGES = [
  { tag: "en", name: "English" },
  { tag: "de", name: "Deutsch" },
  { tag: "es", name: "Español" },
  { tag: "fr", name: "Français" },
  { tag: "it", name: "Italiano" },
  { tag: "nl", name: "Nederlands" },
  { tag: "pl", name: "Polski" },
  { tag: "pt-BR", name: "Português (Brasil)" },
  { tag: "ru", name: "Русский" },
  { tag: "uk", name: "Українська" },
  { tag: "ja", name: "日本語" },
  { tag: "ko", name: "한국어" },
  { tag: "fil", name: "Tagalog" },
] as const;

export type LanguageTag = (typeof LANGUAGES)[number]["tag"];

type Plural = Partial<Record<Intl.LDMLPluralRule, string>>;
type Catalog = Record<string, string | Plural>;
type Vars = Record<string, string | number | undefined | null>;

const catalogs = import.meta.glob<Catalog>("../../../i18n/*.json", { import: "default" });

let lang: LanguageTag = "en";
let catalog: Catalog = {};
let plurals = new Intl.PluralRules("en");
const listeners = new Set<() => void>();

const STORED = "marquee.language";

/** The language showing now. */
export const language = (): LanguageTag => lang;

/** The locale for dates and numbers: the app's language. */
export const locale = (): string => lang;

/** The supported language for a tag such as de-AT or pt-PT, if any. */
export function matchLanguage(tag?: string | null): LanguageTag | undefined {
  if (!tag) return undefined;
  if (/^tl(-|$)/i.test(tag)) return "fil"; // Tagalog: tl and fil
  const exact = LANGUAGES.find((l) => l.tag.toLowerCase() === tag.toLowerCase());
  if (exact) return exact.tag;
  const base = (tag.split("-")[0] ?? "").toLowerCase();
  return LANGUAGES.find((l) => l.tag.startsWith(base) && (l.tag.length === base.length || l.tag[base.length] === "-"))?.tag;
}

/** The device's language, when the apps come in it, else English. */
export function deviceLanguage(): LanguageTag {
  for (const l of navigator.languages ?? [navigator.language]) {
    const m = matchLanguage(l);
    if (m) return m;
  }
  return "en";
}

/** The language to start in: the one last used on this browser, else the device's. */
export function initialLanguage(): LanguageTag {
  return matchLanguage(localStorage.getItem(STORED)) ?? deviceLanguage();
}

/**
 * Shows the app in a language: the person's choice (preferences.language), or the device's
 * when they haven't made one. Resolves once its text has loaded.
 */
export async function setLanguage(choice?: string | null): Promise<void> {
  const next = matchLanguage(choice) ?? deviceLanguage();
  if (choice) localStorage.setItem(STORED, next);
  else localStorage.removeItem(STORED);
  if (next === lang && (next === "en" || Object.keys(catalog).length)) return;
  const load = catalogs[`../../../i18n/${next}.json`];
  const loaded = next === "en" || !load ? {} : await load().catch(() => ({}));
  lang = next;
  catalog = loaded;
  plurals = new Intl.PluralRules(next);
  document.documentElement.lang = next;
  listeners.forEach((l) => l());
}

/** For LanguageRoot: re-render when the language changes. */
export function subscribeLanguage(fn: () => void) {
  listeners.add(fn);
  return () => {
    listeners.delete(fn);
  };
}

function fill(s: string, vars?: Vars): string {
  if (!vars) return s;
  return s.replace(/\{(\w+)\}/g, (m, k: string) => {
    const v = vars[k];
    if (v == null) return m;
    return typeof v === "number" ? v.toLocaleString(lang) : v;
  });
}

/**
 * Text in the app's language; {name} is replaced by vars.name. A "context::text" key (see
 * tc) shows its text part in English.
 */
export function t(text: string, vars?: Vars): string {
  const tr = catalog[text];
  if (typeof tr === "string" && tr) return fill(tr, vars);
  const ctx = text.indexOf("::");
  return fill(ctx > 0 ? text.slice(ctx + 2) : text, vars);
}

/**
 * Text whose English is the same as other text that means something else, told apart by a
 * context: tc("theme group", "Seasons") isn't TV seasons. The catalog key is "context::text".
 */
export function tc(context: string, text: string, vars?: Vars): string {
  return t(`${context}::${text}`, vars);
}

/** Text that depends on a count, with {count} replaced by the count. */
export function tn(one: string, other: string, count: number, vars?: Vars): string {
  const tr = catalog[other];
  const all = { ...vars, count };
  if (tr && typeof tr === "object") {
    const form = tr[plurals.select(count)] ?? tr.other;
    if (form) return fill(form, all);
  }
  return fill(count === 1 ? one : other, all);
}

/** Marks text for translation where it's defined (a constant); show it with t(). */
export const tk = <S extends string>(text: S): S => text;

type Part = string | ((inner: string) => ReactNode);

/**
 * Text with elements inside it: <name>inner</name> becomes parts.name(inner), and {name}
 * becomes parts.name (a string or number).
 */
export function tr(text: string, parts: Record<string, Part | number | null | undefined>): ReactNode {
  const vars: Vars = {};
  for (const [k, v] of Object.entries(parts)) if (typeof v !== "function") vars[k] = v as string | number;
  const s = t(text, vars);
  const out: ReactNode[] = [];
  const re = /<(\w+)>(.*?)<\/\1>/gs;
  let last = 0;
  let m: RegExpExecArray | null;
  while ((m = re.exec(s))) {
    if (m.index > last) out.push(s.slice(last, m.index));
    const name = m[1] ?? "";
    const inner = m[2] ?? "";
    const fn = parts[name];
    out.push(typeof fn === "function" ? createElement(Fragment, { key: out.length }, fn(inner)) : inner);
    last = m.index + m[0].length;
  }
  if (last < s.length) out.push(s.slice(last));
  return createElement(Fragment, null, ...out);
}

/** A language's name in the app's language, from its ISO 639 code (eng, ger, fr…). */
export function languageName(code?: string | null): string {
  if (!code || code === "und") return t("Unknown");
  const two = iso1[code.toLowerCase()] ?? code;
  try {
    const n = new Intl.DisplayNames([lang], { type: "language" }).of(two);
    if (n && n.toLowerCase() !== two.toLowerCase()) return n.charAt(0).toLocaleUpperCase(lang) + n.slice(1);
  } catch {
    /* not a code Intl knows */
  }
  return code.toUpperCase();
}

// ISO 639-2 (B and T) codes to ISO 639-1, for Intl.DisplayNames.
const iso1: Record<string, string> = {
  eng: "en", spa: "es", fre: "fr", fra: "fr", ger: "de", deu: "de", ita: "it", jpn: "ja", kor: "ko", chi: "zh", zho: "zh",
  por: "pt", rus: "ru", dut: "nl", nld: "nl", swe: "sv", dan: "da", nor: "no", nob: "nb", nno: "nn", fin: "fi", pol: "pl",
  cze: "cs", ces: "cs", hun: "hu", gre: "el", ell: "el", tur: "tr", ara: "ar", heb: "he", hin: "hi", tha: "th", vie: "vi",
  ind: "id", may: "ms", msa: "ms", ukr: "uk", rum: "ro", ron: "ro", ice: "is", isl: "is", per: "fa", fas: "fa", slo: "sk",
  slk: "sk", bul: "bg", hrv: "hr", srp: "sr", slv: "sl", cat: "ca", tam: "ta", tel: "te", ben: "bn", fil: "fil", tgl: "fil",
  est: "et", lav: "lv", lit: "lt", baq: "eu", eus: "eu", glg: "gl", wel: "cy", cym: "cy", gle: "ga", urd: "ur", mal: "ml",
  kan: "kn", mar: "mr", pan: "pa", guj: "gu", afr: "af", swa: "sw", zul: "zu", lat: "la", yue: "yue", cmn: "zh",
};
