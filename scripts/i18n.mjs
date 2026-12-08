#!/usr/bin/env node
// The apps' text for translation (USER-24). Collects every t("…"), tn("…", "…"), tr("…"),
// tk("…") and tc("context", "…") (key "context::text") with a plain string from the web app (web/src), the Android app
// (android/app/src/main) and the Apple apps (apple/App, apple/MarqueeKit), and writes
// i18n/keys.json: each English text, its plural pair, and where it's used. The catalogs,
// i18n/<tag>.json, map the English text to the translation (an object of plural forms for
// tn() text). With --check, lists per catalog what it lacks or no longer uses.
//   node scripts/i18n.mjs [--check [--verbose]]
import { existsSync, readFileSync, readdirSync, statSync, writeFileSync } from "node:fs";
import { join, relative } from "node:path";
import { fileURLToPath } from "node:url";

const repo = fileURLToPath(new URL("..", import.meta.url));
const out = join(repo, "i18n");
const sources = [
  { client: "web", dir: "web/src", ext: /\.(tsx?|mts)$/, skip: /\.test\.|\.gen\.|\/i18n\// },
  { client: "android", dir: "android/app/src/main", ext: /\.kt$/, skip: /\/i18n\/I18n\.kt$/ },
  { client: "apple", dir: "apple/App", ext: /\.swift$/, skip: /Generated/ },
  { client: "apple", dir: "apple/MarqueeKit/Sources", ext: /\.swift$/, skip: /Generated|I18n\.swift$/ },
  { client: "server", dir: "server/internal", ext: /\.go$/, skip: /_test\.go$|\.gen\.go$|\/i18n\// },
  { client: "server", dir: "server/cmd", ext: /\.go$/, skip: /_test\.go$/ },
];

// A string literal: "…" (and '…' or `…` without ${} in TypeScript).
const lit = {
  web: String.raw`("(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'|\x60(?:[^\x60\\$]|\\.)*\x60)`,
  android: String.raw`("(?:[^"\\$\n]|\\.)*")`,
  apple: String.raw`("(?:[^"\\\n]|\\[^(])*")`,
  server: String.raw`("(?:[^"\\\n]|\\.)*"|\x60[^\x60]*\x60)`,
};
function unquote(s) {
  const q = s[0];
  const body = s.slice(1, -1);
  if (q === "`") return body.replace(/\\`/g, "`").replace(/\\\\/g, "\\"); // (Go raw strings have no escapes; keys don't use them)
  if (q === "'") return JSON.parse('"' + body.replace(/\\'/g, "'").replace(/"/g, '\\"') + '"');
  return JSON.parse(s.replace(/\\\$/g, "$"));
}

const keys = new Map(); // text -> { one?, where: Set<client> , files: Set }
const add = (k, client, file, one) => {
  const e = keys.get(k) ?? { where: new Set(), files: new Set() };
  if (one) e.one = one;
  e.where.add(client);
  e.files.add(file);
  keys.set(k, e);
};
let files = 0;
for (const s of sources) {
  const root = join(repo, s.dir);
  if (!existsSync(root)) continue;
  // Go: i18n.T(ctx, "…"), i18n.TN(ctx, "…", "…", n), i18n.TC(ctx, "context", "…"), i18n.K("…").
  const go = s.client === "server";
  const arg = String.raw`[^,()]+(?:\([^()]*\))?\s*,\s*`; // the context argument
  const single = go
    ? new RegExp(String.raw`\bi18n\.(T\(\s*` + arg + "|K\\(\\s*)" + lit.server, "g")
    : new RegExp(String.raw`(?<![\w.])(t|tr|tk)\(\s*` + lit[s.client], "g");
  const ctx = go
    ? new RegExp(String.raw`\bi18n\.TC\(\s*` + arg + lit.server + String.raw`\s*,\s*` + lit.server, "g")
    : new RegExp(String.raw`(?<![\w.])tc\(\s*` + lit[s.client] + String.raw`\s*,\s*` + lit[s.client], "g");
  const plural = go
    ? new RegExp(String.raw`\bi18n\.TN\(\s*` + arg + lit.server + String.raw`\s*,\s*` + lit.server, "g")
    : new RegExp(String.raw`(?<![\w.])tn\(\s*` + lit[s.client] + String.raw`\s*,\s*` + lit[s.client], "g");
  (function walk(d) {
    for (const n of readdirSync(d)) {
      const p = join(d, n);
      if (statSync(p).isDirectory()) walk(p);
      else if (s.ext.test(n) && !s.skip.test(p)) {
        files++;
        const src = readFileSync(p, "utf8");
        const rel = relative(repo, p);
        for (const m of src.matchAll(single)) add(unquote(m[2]), s.client, rel);
        for (const m of src.matchAll(plural)) add(unquote(m[2]), s.client, rel, unquote(m[1]));
        for (const m of src.matchAll(ctx)) add(`${unquote(m[1])}::${unquote(m[2])}`, s.client, rel);
      }
    }
  })(root);
}

const sorted = [...keys.keys()].sort();
const listing = {};
for (const k of sorted) {
  const e = keys.get(k);
  listing[k] = { ...(e.one ? { one: e.one } : {}), in: [...e.where].sort().join(","), files: [...e.files].sort().slice(0, 3) };
}
writeFileSync(join(out, "keys.json"), JSON.stringify(listing, null, 1) + "\n");
const by = (c) => sorted.filter((k) => keys.get(k).where.has(c)).length;
console.log(`${sorted.length} texts (${sorted.filter((k) => keys.get(k).one).length} plural; web ${by("web")}, android ${by("android")}, apple ${by("apple")}, server ${by("server")}) in ${files} files`);

if (process.argv.includes("--check")) {
  for (const n of readdirSync(out).filter((n) => /^[a-z]{2,3}(-[A-Z]{2})?\.json$/.test(n)).sort()) {
    const cat = JSON.parse(readFileSync(join(out, n), "utf8"));
    const missing = sorted.filter((k) => !(k in cat));
    const unused = Object.keys(cat).filter((k) => !keys.has(k));
    const shape = sorted.filter((k) => k in cat && (typeof cat[k] === "object") !== !!keys.get(k).one);
    const lost = sorted.filter((k) => {
      const v = cat[k];
      if (v == null || typeof v === "object" !== !!keys.get(k).one) return false;
      const want = new Set([...k.matchAll(/\{(\w+)\}|<(\w+)>/g)].map((m) => m[1] ?? m[2]));
      if (keys.get(k).one) want.delete("count");
      const forms = typeof v === "string" ? [v] : Object.values(v);
      return forms.some((f) => [...want].some((w) => !f.includes(`{${w}}`) && !f.includes(`<${w}>`)));
    });
    console.log(`${n}: ${missing.length} missing, ${unused.length} unused, ${shape.length} wrong shape, ${lost.length} lost placeholders`);
    if (process.argv.includes("--verbose"))
      for (const [what, list] of [["missing", missing], ["unused", unused], ["shape", shape], ["placeholders", lost]])
        for (const k of list) console.log(`  ${what}: ${k}`);
  }
}
