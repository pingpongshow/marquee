# Translations

The apps' text in each language (USER-24), shared by the web app, the Android app and the Apple apps.

- `<tag>.json` is a catalog: English text → translation. Counted text (`tn()`) maps to an object of plural forms (`one`, `few`, `many`, `other`, as the language needs). A key `context::text` is text whose English means something else elsewhere.
- `keys.json` lists every English text the apps use, where, and the singular of counted text. It's written by `node scripts/i18n.mjs`; don't edit it.
- English needs no catalog. Text a catalog lacks shows in English.

In code, text goes through `t("…")`, `tn("one", "other", n)`, `tc("context", "…")`, `tr("…")` (web, inline elements) or `tk("…")` (text kept in a constant, shown with `t(label)`), with `{name}` placeholders. The helpers are `web/src/i18n/index.ts`, `android/app/src/main/java/app/marquee/i18n/I18n.kt` and `apple/MarqueeKit/Sources/MarqueeKit/I18n.swift`.

After changing text, run `node scripts/i18n.mjs --check` to see what each catalog lacks (`--verbose` lists it).
