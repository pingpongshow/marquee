package app.marquee.i18n

import android.content.Context
import android.icu.text.PluralRules
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONObject
import java.text.NumberFormat
import java.util.Locale

/**
 * The app's text in the person's language (USER-24), shared with the web and Apple apps.
 *
 * The English text is the key: t("Save to library"). A catalog per language (i18n/<tag>.json
 * at the top of the repository, bundled as assets; see scripts/i18n.mjs) maps it to the
 * translation; English needs none, and text a catalog lacks shows in English. {name} in the
 * text is replaced by the value given for name.
 *
 *   t("Saved to {folder}", "folder" to folder)
 *   tn("{count} episode", "{count} episodes", n)      // plurals; {count} is n
 *   tk("Recently added")   // marks text kept in a constant; show it with t(label)
 *
 * Keys must be plain string literals (no $ templates) so the script finds them. The whole UI
 * is composed afresh when the language changes (MarqueeRoot keys on [I18n.language]), so t()
 * needs no state of its own.
 */
object I18n {
    data class Language(val tag: String, val name: String)

    /** The languages the apps come in, with their own names for themselves. */
    val languages = listOf(
        Language("en", "English"), Language("de", "Deutsch"), Language("es", "Español"),
        Language("fr", "Français"), Language("it", "Italiano"), Language("nl", "Nederlands"),
        Language("pl", "Polski"), Language("pt-BR", "Português (Brasil)"), Language("ru", "Русский"),
        Language("uk", "Українська"), Language("ja", "日本語"), Language("ko", "한국어"),
        Language("fil", "Tagalog"),
    )

    /** The language showing now; the UI recomposes when it changes. */
    var language by mutableStateOf("en")
        private set

    // A plain map, so unit tests (where org.json is a stub) can call t() in English.
    internal var catalog: Map<String, Any> = emptyMap()
    internal var locale: Locale = Locale.ENGLISH
    // Set with the language; English needs none (tn falls back to one/other).
    private var pluralRules: PluralRules? = null

    /** The supported language for a tag such as de-AT or pt-PT, if any. */
    fun match(tag: String?): String? {
        if (tag.isNullOrBlank()) return null
        if (tag == "tl" || tag.startsWith("tl-") || tag.startsWith("tl_")) return "fil" // Tagalog: tl and fil
        languages.firstOrNull { it.tag.equals(tag, ignoreCase = true) }?.let { return it.tag }
        val base = tag.substringBefore('-').substringBefore('_').lowercase()
        return languages.firstOrNull { it.tag.substringBefore('-') == base }?.tag
    }

    /** The device's language when the apps come in it, else English. */
    fun deviceLanguage(): String {
        val list = android.content.res.Resources.getSystem().configuration.locales
        for (i in 0 until list.size()) match(list[i].toLanguageTag())?.let { return it }
        return "en"
    }

    /**
     * Shows the app in a language: the person's choice (preferences.language), or the
     * device's when they haven't made one. Remembered for the next start.
     */
    fun use(context: Context, choice: String?) {
        val next = match(choice) ?: deviceLanguage()
        context.getSharedPreferences("i18n", Context.MODE_PRIVATE).edit().putString("language", choice?.let { match(it) }).apply()
        if (next == language && (next == "en" || catalog.isNotEmpty())) return
        catalog = if (next == "en") emptyMap() else runCatching {
            val json = JSONObject(context.assets.open("$next.json").bufferedReader().use { it.readText() })
            json.keys().asSequence().associateWith { k ->
                val v = json.get(k)
                if (v is JSONObject) v.keys().asSequence().associateWith { f -> v.getString(f) } else v.toString()
            }
        }.getOrDefault(emptyMap())
        locale = Locale.forLanguageTag(next)
        pluralRules = PluralRules.forLocale(locale)
        language = next
    }

    /** At start: the language chosen last time on this device, else the device's. */
    fun start(context: Context) {
        use(context, context.getSharedPreferences("i18n", Context.MODE_PRIVATE).getString("language", null))
    }

    internal fun fill(s: String, vars: Array<out Pair<String, Any?>>): String {
        if (vars.isEmpty()) return s
        var out = s
        for ((k, v) in vars) {
            if (v == null) continue
            val text = if (v is Number) NumberFormat.getInstance(locale).format(v) else v.toString()
            out = out.replace("{$k}", text)
        }
        return out
    }

    internal fun plural(entry: Any?, count: Number): String? {
        val forms = entry as? Map<*, *> ?: return null
        val form = pluralRules?.select(count.toDouble()) ?: "other"
        return ((forms[form] as? String)?.ifEmpty { null } ?: (forms["other"] as? String))?.ifEmpty { null }
    }
}

/**
 * Text in the app's language; {name} is replaced by the value given for name. A
 * "context::text" key (see tc) shows its text part in English.
 */
fun t(text: String, vararg vars: Pair<String, Any?>): String {
    val tr = I18n.catalog[text] as? String
    if (!tr.isNullOrEmpty()) return I18n.fill(tr, vars)
    val ctx = text.indexOf("::")
    return I18n.fill(if (ctx > 0) text.substring(ctx + 2) else text, vars)
}

/**
 * Text whose English is the same as other text meaning something else, told apart by a
 * context: tc("theme group", "Seasons"). The catalog key is "context::text".
 */
fun tc(context: String, text: String, vararg vars: Pair<String, Any?>): String = t("$context::$text", *vars)

/** Text that depends on a count, with {count} replaced by the count. */
fun tn(one: String, other: String, count: Number, vararg vars: Pair<String, Any?>): String {
    val all = arrayOf("count" to count, *vars)
    val tr = I18n.plural(I18n.catalog[other], count)
    return I18n.fill(tr ?: if (count.toDouble() == 1.0) one else other, all)
}

/** Marks text for translation where it's defined (a constant); show it with t(). */
fun tk(text: String): String = text

/** The app's locale, for dates and numbers. */
fun appLocale(): Locale = I18n.locale

/** A language's name in the app's language, from its ISO 639 code (eng, ger, fr…). */
fun languageName(code: String?): String {
    if (code.isNullOrBlank() || code == "und") return t("Unknown")
    val name = Locale.forLanguageTag(iso1[code.lowercase()] ?: code).getDisplayLanguage(I18n.locale)
    return if (name.isBlank() || name.equals(code, ignoreCase = true)) code.uppercase()
    else name.replaceFirstChar { it.titlecase(I18n.locale) }
}

// ISO 639-2 (B and T) codes to ISO 639-1.
private val iso1 = mapOf(
    "eng" to "en", "spa" to "es", "fre" to "fr", "fra" to "fr", "ger" to "de", "deu" to "de", "ita" to "it", "jpn" to "ja",
    "kor" to "ko", "chi" to "zh", "zho" to "zh", "por" to "pt", "rus" to "ru", "dut" to "nl", "nld" to "nl", "swe" to "sv",
    "dan" to "da", "nor" to "no", "nob" to "nb", "fin" to "fi", "pol" to "pl", "cze" to "cs", "ces" to "cs", "hun" to "hu",
    "gre" to "el", "ell" to "el", "tur" to "tr", "ara" to "ar", "heb" to "he", "hin" to "hi", "tha" to "th", "vie" to "vi",
    "ind" to "id", "may" to "ms", "msa" to "ms", "ukr" to "uk", "rum" to "ro", "ron" to "ro", "ice" to "is", "isl" to "is",
    "per" to "fa", "fas" to "fa", "slo" to "sk", "slk" to "sk", "bul" to "bg", "hrv" to "hr", "srp" to "sr", "slv" to "sl",
    "cat" to "ca", "tam" to "ta", "tel" to "te", "ben" to "bn", "tgl" to "fil", "fil" to "fil", "est" to "et", "lav" to "lv", "lit" to "lt",
)

/** How long ago (or how soon) a moment is, like "5 minutes ago" or "yesterday", in the app's language. */
fun relativeTime(millis: Long, now: Long = System.currentTimeMillis()): String {
    val f = android.icu.text.RelativeDateTimeFormatter.getInstance(android.icu.util.ULocale.forLocale(I18n.locale))
    val secs = (now - millis) / 1000
    val dir = if (secs >= 0) android.icu.text.RelativeDateTimeFormatter.Direction.LAST else android.icu.text.RelativeDateTimeFormatter.Direction.NEXT
    val a = kotlin.math.abs(secs).toDouble()
    val (n, unit) = when {
        a < 60 -> return f.format(android.icu.text.RelativeDateTimeFormatter.Direction.PLAIN, android.icu.text.RelativeDateTimeFormatter.AbsoluteUnit.NOW)
        a < 3600 -> (a / 60).toLong() to android.icu.text.RelativeDateTimeFormatter.RelativeUnit.MINUTES
        a < 86400 -> (a / 3600).toLong() to android.icu.text.RelativeDateTimeFormatter.RelativeUnit.HOURS
        a < 7 * 86400 -> (a / 86400).toLong() to android.icu.text.RelativeDateTimeFormatter.RelativeUnit.DAYS
        a < 30 * 86400 -> (a / (7 * 86400)).toLong() to android.icu.text.RelativeDateTimeFormatter.RelativeUnit.WEEKS
        a < 365 * 86400 -> (a / (30 * 86400)).toLong() to android.icu.text.RelativeDateTimeFormatter.RelativeUnit.MONTHS
        else -> (a / (365 * 86400)).toLong() to android.icu.text.RelativeDateTimeFormatter.RelativeUnit.YEARS
    }
    return f.format(n.toDouble(), dir, unit)
}
