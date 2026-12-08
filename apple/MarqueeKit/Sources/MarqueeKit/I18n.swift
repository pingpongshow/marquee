import Foundation
import Observation

/// The apps' text in the person's language (USER-24), shared with the web and Android apps.
///
/// The English text is the key: `t("Save to library")`. A catalog per language
/// (i18n/<tag>.json at the top of the repository, bundled with each app; see
/// scripts/i18n.mjs) maps it to the translation; English needs none, and text a catalog
/// lacks shows in English. `{name}` in the text is replaced by `vars["name"]`.
///
///     t("Saved to {folder}", ["folder": folder])
///     tn("{count} episode", "{count} episodes", n)     // plurals; {count} is n
///     tk("Recently added")   // marks text kept in a constant; show it with t(label)
///
/// Keys must be plain string literals (no `\(…)`) so the script finds them. Show the result
/// with `Text(verbatim:)` or `Text(_: String)`, never as a `LocalizedStringKey`. The whole UI
/// is built afresh when the language changes (RootView's `.id(I18n.shared.language)`), so
/// `t()` needs no state of its own.
@MainActor @Observable
public final class I18n {
    public static let shared = I18n()

    public struct Language: Identifiable, Sendable {
        public let tag: String
        public let name: String
        public var id: String { tag }
    }

    /// The languages the apps come in, with their own names for themselves.
    public static let languages: [Language] = [
        .init(tag: "en", name: "English"), .init(tag: "de", name: "Deutsch"), .init(tag: "es", name: "Español"),
        .init(tag: "fr", name: "Français"), .init(tag: "it", name: "Italiano"), .init(tag: "nl", name: "Nederlands"),
        .init(tag: "pl", name: "Polski"), .init(tag: "pt-BR", name: "Português (Brasil)"), .init(tag: "ru", name: "Русский"),
        .init(tag: "uk", name: "Українська"), .init(tag: "ja", name: "日本語"), .init(tag: "ko", name: "한국어"),
        .init(tag: "fil", name: "Tagalog"),
    ]

    /// The language showing now; RootView rebuilds the UI when it changes.
    public private(set) var language = "en"

    private static let stored = "marquee.language"

    private init() {
        use(UserDefaults.standard.string(forKey: Self.stored))
    }

    /// The supported language for a tag such as de-AT or pt-PT, if any.
    public static func match(_ tag: String?) -> String? {
        guard let tag, !tag.isEmpty else { return nil }
        if tag == "tl" || tag.hasPrefix("tl-") || tag.hasPrefix("tl_") { return "fil" } // Tagalog: tl and fil
        if let l = languages.first(where: { $0.tag.caseInsensitiveCompare(tag) == .orderedSame }) { return l.tag }
        let base = tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.lowercased() } ?? ""
        return languages.first(where: { $0.tag.split(separator: "-").first.map(String.init) == base })?.tag
    }

    /// The device's language when the apps come in it, else English.
    public static func deviceLanguage() -> String {
        for l in Locale.preferredLanguages { if let m = match(l) { return m } }
        return "en"
    }

    /// Shows the app in a language: the person's choice (preferences.language), or the
    /// device's when they haven't made one. Remembered for the next start.
    public func use(_ choice: String?) {
        let chosen = Self.match(choice)
        UserDefaults.standard.set(chosen, forKey: Self.stored)
        let next = chosen ?? Self.deviceLanguage()
        guard next != language || (next != "en" && I18nCatalog.current.entries.isEmpty) else { return }
        I18nCatalog.current = I18nCatalog(tag: next)
        language = next
    }
}

/// The loaded catalog; read from any thread by t().
final class I18nCatalog: @unchecked Sendable {
    nonisolated(unsafe) static var current = I18nCatalog(tag: "en")

    let tag: String
    let locale: Locale
    let entries: [String: Any]

    init(tag: String) {
        self.tag = tag
        locale = Locale(identifier: tag)
        if tag != "en", let url = Bundle.main.url(forResource: tag, withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            entries = json
        } else {
            entries = [:]
        }
    }

    func fill(_ s: String, _ vars: [String: Any]) -> String {
        guard !vars.isEmpty else { return s }
        var out = s
        let numbers = NumberFormatter()
        numbers.locale = locale
        numbers.numberStyle = .decimal
        for (k, v) in vars {
            let text: String
            switch v {
            case let n as Int: text = numbers.string(from: NSNumber(value: n)) ?? "\(n)"
            case let n as Int64: text = numbers.string(from: NSNumber(value: n)) ?? "\(n)"
            case let n as Double: text = numbers.string(from: NSNumber(value: n)) ?? "\(n)"
            default: text = "\(v)"
            }
            out = out.replacingOccurrences(of: "{\(k)}", with: text)
        }
        return out
    }

    /// The CLDR plural category of a whole number in this language.
    func category(_ n: Int) -> String {
        let n = abs(n), m10 = n % 10, m100 = n % 100
        switch tag.split(separator: "-").first ?? "" {
        case "ja", "ko": return "other"
        case "fil": return [4, 6, 9].contains(m10) ? "other" : "one"
        case "fr", "pt": return n == 0 || n == 1 ? "one" : "other"
        case "pl":
            if n == 1 { return "one" }
            return (2...4).contains(m10) && !(12...14).contains(m100) ? "few" : "many"
        case "ru", "uk":
            if m10 == 1 && m100 != 11 { return "one" }
            return (2...4).contains(m10) && !(12...14).contains(m100) ? "few" : "many"
        default: return n == 1 ? "one" : "other"
        }
    }
}

/// Text in the app's language; `{name}` is replaced by `vars["name"]`.
public func t(_ text: String, _ vars: [String: Any] = [:]) -> String {
    let c = I18nCatalog.current
    if let tr = c.entries[text] as? String, !tr.isEmpty { return c.fill(tr, vars) }
    // A "context::text" key (tc) shows its text part in English.
    if let r = text.range(of: "::"), r.lowerBound != text.startIndex { return c.fill(String(text[r.upperBound...]), vars) }
    return c.fill(text, vars)
}

/// Text that depends on a count, with `{count}` replaced by the count.
public func tn(_ one: String, _ other: String, _ count: Int, _ vars: [String: Any] = [:]) -> String {
    let c = I18nCatalog.current
    var all = vars
    all["count"] = count
    if let forms = c.entries[other] as? [String: String],
       let form = forms[c.category(count)] ?? forms["other"], !form.isEmpty {
        return c.fill(form, all)
    }
    return c.fill(count == 1 ? one : other, all)
}

/// Marks text for translation where it's defined (a constant); show it with t().
public func tk(_ text: String) -> String { text }

/// Text whose English is the same as other text meaning something else, told apart by a
/// context: `tc("theme group", "Seasons")`. The catalog key is "context::text".
public func tc(_ context: String, _ text: String, _ vars: [String: Any] = [:]) -> String {
    t("\(context)::\(text)", vars)
}

/// Translated text with Markdown (**bold**, *italic*, [links](url)) for `Text(md(t("…")))`.
public func md(_ text: String) -> AttributedString {
    (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
}

/// The app's locale, for dates and numbers.
public func appLocale() -> Locale { I18nCatalog.current.locale }

/// A language's name in the app's language, from its ISO 639 code (eng, ger, fr…).
public func languageName(_ code: String?) -> String {
    guard let code, !code.isEmpty, code != "und" else { return t("Unknown") }
    let loc = appLocale()
    let two = iso1[code.lowercased()] ?? code
    guard let name = loc.localizedString(forLanguageCode: two), name.lowercased() != two.lowercased() else {
        return code.uppercased()
    }
    return name.prefix(1).uppercased(with: loc) + name.dropFirst()
}

// ISO 639-2 (B and T) codes to ISO 639-1.
private let iso1: [String: String] = [
    "eng": "en", "spa": "es", "fre": "fr", "fra": "fr", "ger": "de", "deu": "de", "ita": "it", "jpn": "ja", "kor": "ko",
    "chi": "zh", "zho": "zh", "por": "pt", "rus": "ru", "dut": "nl", "nld": "nl", "swe": "sv", "dan": "da", "nor": "no",
    "nob": "nb", "fin": "fi", "pol": "pl", "cze": "cs", "ces": "cs", "hun": "hu", "gre": "el", "ell": "el", "tur": "tr",
    "ara": "ar", "heb": "he", "hin": "hi", "tha": "th", "vie": "vi", "ind": "id", "may": "ms", "msa": "ms", "ukr": "uk",
    "rum": "ro", "ron": "ro", "ice": "is", "isl": "is", "per": "fa", "fas": "fa", "slo": "sk", "slk": "sk", "bul": "bg",
    "hrv": "hr", "srp": "sr", "slv": "sl", "cat": "ca", "tam": "ta", "tel": "te", "ben": "bn", "tgl": "fil", "fil": "fil", "est": "et",
    "lav": "lv", "lit": "lt",
]
