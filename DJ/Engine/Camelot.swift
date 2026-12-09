import Foundation

/// Keys on the Camelot wheel ("8A" = A minor, "8B" = C major): which mix, and what a key shift
/// does to them (DJ-5, DJ-11). A semitone up is seven steps round the wheel, the letter kept.
public enum Camelot {
    /// The number (1–12) and letter of a code, or nil.
    static func parse(_ code: String) -> (Int, Character)? {
        let s = code.trimmingCharacters(in: .whitespaces).uppercased()
        guard let letter = s.last, letter == "A" || letter == "B", let n = Int(s.dropLast()), (1...12).contains(n) else { return nil }
        return (n, letter)
    }

    /// The key `semitones` higher (+) or lower (−).
    public static func shifted(_ code: String, by semitones: Int) -> String {
        guard semitones != 0, let (n, l) = parse(code) else { return code }
        let m = ((n - 1 + 7 * semitones) % 12 + 12) % 12 + 1
        return "\(m)\(l)"
    }

    /// The wheel number (1–12).
    public static func number(_ code: String?) -> Int? { code.flatMap(parse)?.0 }

    /// Hue round the wheel, 1 → red … 12.
    public static func hue(_ code: String?) -> Double? { number(code).map { Double(($0 - 1) % 12) / 12 } }

    /// Whether two keys mix: the same key, one step round the wheel, or the relative major/minor.
    public static func compatible(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b, let (na, la) = parse(a), let (nb, lb) = parse(b) else { return false }
        if na == nb { return true }
        let step = ((nb - na) % 12 + 12) % 12
        return la == lb && (step == 1 || step == 11)
    }

    /// The smallest shift (0 first, then ±1 … ±`limit`, up before down) that makes `incoming`
    /// mix with `outgoing`, or nil.
    public static func shift(toMix incoming: String, with outgoing: String, limit: Int = 1) -> Int? {
        guard parse(incoming) != nil, parse(outgoing) != nil else { return nil }
        for s in [0] + (1...max(1, limit)).flatMap({ [$0, -$0] }) where compatible(shifted(incoming, by: s), outgoing) {
            return s
        }
        return nil
    }
}
