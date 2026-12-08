import Foundation

/// Runs a UI test in one of the apps' languages (USER-24), for checking how each fits:
/// MARQUEE_TEST_LANG=de (with MARQUEE_TEST_CATALOG, the path of i18n/de.json) launches the app in
/// German, as both the device's and the account's language. Tests find elements through
/// `L("English text")`, which gives the text in that language; without a language set it gives
/// the English back, so the same tests run in English as before.
enum UITestLanguage {
    static let tag: String? = ProcessInfo.processInfo.environment["MARQUEE_TEST_LANG"].flatMap { $0.isEmpty ? nil : $0 }

    private static let catalog: [String: Any] = {
        guard tag != nil, let path = ProcessInfo.processInfo.environment["MARQUEE_TEST_CATALOG"],
              let data = FileManager.default.contents(atPath: path),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return json
    }()

    /// The text in the test's language: the catalog's entry for it, else for it with a context
    /// ("context::text"), else, for the start of a text with a value ("Profile:" of
    /// "Profile: {name}"), that start of the translation; else the text itself.
    static func text(_ english: String) -> String {
        guard !catalog.isEmpty else { return english }
        if let s = catalog[english] as? String { return s }
        if let (_, v) = catalog.first(where: { $0.key.hasSuffix("::" + english) }), let s = v as? String { return s }
        // "Watch " is the start of "Watch {channel}" rather than of "Watch {title} again".
        let rest = { (key: String) in key.dropFirst(english.count).trimmingCharacters(in: .whitespaces) }
        let starts = catalog.filter { $0.key.hasPrefix(english) && rest($0.key).hasPrefix("{") }
        if let (_, v) = starts.first(where: { rest($0.key).range(of: #"^\{\w+\}$"#, options: .regularExpression) != nil }) ?? starts.first,
           let s = v as? String, let brace = s.firstIndex(of: "{") {
            let start = s[..<brace].trimmingCharacters(in: .whitespaces)
            if !start.isEmpty { return start }
        }
        return english
    }

    /// Launch arguments for the language: the device's (the sign-in screens before an account
    /// is known); the account's is set with `setAccountLanguage`.
    static var launchArguments: [String] {
        guard let tag else { return [] }
        return ["-AppleLanguages", "(\(tag))", "-AppleLocale", tag.replacingOccurrences(of: "-", with: "_")]
    }

    /// Sets the signed-in account's language to the test's (PATCH /me with the admin's token),
    /// or back to the device's without one.
    static func setAccountLanguage(server: String, token: String?) {
        guard let token else { return }
        let base = server.hasPrefix("http") ? server : "http://" + server
        var req = URLRequest(url: URL(string: base + "/api/v1/me")!)
        req.httpMethod = "PATCH"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["preferences": ["language": tag ?? ""]])
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { _, _, _ in done.signal() }.resume()
        _ = done.wait(timeout: .now() + 15)
    }
}

/// The text in the test's language (see UITestLanguage).
func L(_ english: String) -> String { UITestLanguage.text(english) }
