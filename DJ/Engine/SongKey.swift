import Foundation

/// Which song a track is, so a set doesn't play the same song twice from different files: a
/// remaster, the album and the single, a compilation's copy (DJ-11). The title loses its
/// version labels ("2015 Remaster", "Radio Edit", "12 Inch Version", "Original Mix", "Live",
/// a featured artist), the artist is the first one credited; remixes and parts stay apart.
/// A track credited to "Various Artists" (or no one) matches on its title alone. The server's
/// suggestions use the same rules (dj.songKey).
public struct SongKey: Hashable, Sendable {
    public let title: String
    /// Empty when the artist isn't known (or is "Various Artists").
    public let artist: String

    public init(title: String, artist: String) {
        self.title = SongKey.normalTitle(title)
        self.artist = SongKey.normalArtist(artist)
    }

    // Words that mark another song rather than another version of it: kept in the title.
    private static let distinct = ["remix", "rmx", "rework", "bootleg", "vip", "flip", "part", "pt.", "pt ", "mashup", "reprise"]
    // Words that mark a version: a " - …" ending with one of these goes.
    private static let version = ["remaster", "version", "edit", "mix", "live", "mono", "stereo", "single", "radio", "extended",
                                  "original", "bonus", "explicit", "clean", "deluxe", "album", "soundtrack", "feat", "ft.",
                                  "instrumental", "acoustic", "demo", "anniversary", "session"]

    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
    }

    static func letters(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    static func normalTitle(_ raw: String) -> String {
        var s = fold(raw)
        // Bracketed labels: "(2015 Remaster)", "[Live]", "(feat. X)"… but not "(X Remix)" or "(Part 2)".
        var changed = true
        while changed {
            changed = false
            for (open, close) in [("(", ")"), ("[", "]"), ("{", "}")] {
                guard let a = s.range(of: open, options: .backwards), let b = s.range(of: close, range: a.upperBound..<s.endIndex) else { continue }
                let inner = String(s[a.upperBound..<b.lowerBound])
                if distinct.contains(where: { inner.contains($0) }) {
                    // Kept: marked so it's not looked at again, and its words stay in the key.
                    s.replaceSubrange(a.lowerBound..<b.upperBound, with: " \u{1}" + inner + "\u{2} ")
                } else {
                    s.replaceSubrange(a.lowerBound..<b.upperBound, with: " ")
                }
                changed = true
            }
        }
        // " - 2009 Remaster", " – Radio Edit", " - Live at…"
        for dash in [" - ", " – ", " — "] {
            if let r = s.range(of: dash) {
                let tail = String(s[r.upperBound...])
                if !distinct.contains(where: { tail.contains($0) }),
                   version.contains(where: { tail.contains($0) }) || tail.trimmingCharacters(in: .whitespaces).allSatisfy(\.isNumber) {
                    s = String(s[..<r.lowerBound])
                }
            }
        }
        // "Title feat. X" without brackets.
        for f in [" feat. ", " feat ", " ft. ", " featuring "] {
            if let r = s.range(of: f) { s = String(s[..<r.lowerBound]) }
        }
        let key = letters(s)
        return key.isEmpty ? letters(fold(raw)) : key
    }

    static func normalArtist(_ raw: String) -> String {
        var s = " " + fold(raw) + " "
        for sep in [" feat. ", " feat ", " ft. ", " featuring ", " with ", " & ", " and ", ", ", " x ", " vs. ", " vs ", "; ", " / "] {
            if let r = s.range(of: sep) { s = String(s[..<r.lowerBound]) + " " }
        }
        s = s.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("the ") { s.removeFirst(4) }
        let key = letters(s)
        return ["variousartists", "various", "va", "unknownartist", "unknown"].contains(key) ? "" : key
    }
}

/// The songs a set has had: whether another file is one of them.
public struct SongSet: Sendable {
    private var keys: Set<SongKey> = []
    private var titles: Set<String> = []          // every song's title
    private var unknownTitles: Set<String> = []   // titles of songs with no known artist
    private var recordings: Set<String> = []      // MusicBrainz recording ids

    public init() {}

    public mutating func insert(_ k: SongKey, recording: String? = nil) {
        keys.insert(k)
        titles.insert(k.title)
        if k.artist.isEmpty { unknownTitles.insert(k.title) }
        if let recording, !recording.isEmpty { recordings.insert(recording) }
    }

    public func contains(_ k: SongKey, recording: String? = nil) -> Bool {
        if let recording, !recording.isEmpty, recordings.contains(recording) { return true }
        if keys.contains(k) { return true }
        return k.artist.isEmpty ? titles.contains(k.title) : unknownTitles.contains(k.title)
    }
}
