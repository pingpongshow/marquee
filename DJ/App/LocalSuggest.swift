import DJEngine
import Foundation
import MarqueeAPI
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Genre families, as the server groups genre tags (DJ-9): a tag belongs to every family with
/// one of its words in it ("Synthpop" is pop and electronic; "Deep House" is electronic).
enum GenreFamilies {
    static let all: [(id: String, words: [String])] = [
        ("electronic", ["electronic", "electronica", "electro", "edm", "house", "techno", "trance", "dance", "drum and bass",
                        "drum & bass", "drum n bass", "drum'n'bass", "drum 'n' bass", "dnb", "d&b", "jungle", "dubstep", "uk garage", "2-step", "ambient",
                        "downtempo", "idm", "breakbeat", "breaks", "big beat", "trip hop", "trip-hop", "chillout", "chill out", "chillwave", "lounge",
                        "synthwave", "synthpop", "synth-pop", "electropop", "hardstyle", "minimal", "nu disco", "nu-disco", "future bass", "bass music",
                        "glitch", "footwork", "eurodance", "hi-nrg", "club", "rave", "progressive"]),
        ("pop", ["pop", "synthpop", "synth-pop", "k-pop", "j-pop", "europop", "dance-pop", "electropop", "indie pop", "power pop",
                 "art pop", "dream pop", "bubblegum", "adult contemporary", "schlager", "teen pop", "latin pop"]),
        ("rock", ["rock", "punk", "metal", "grunge", "alternative", "indie", "emo", "shoegaze", "post-punk", "new wave", "prog",
                  "psychedelic", "britpop", "surf", "rockabilly", "hardcore punk", "garage rock", "stoner"]),
        ("hiphop", ["hip hop", "hip-hop", "hiphop", "rap", "trap", "grime", "drill", "boom bap", "gangsta", "g-funk"]),
        ("rnb", ["r&b", "rnb", "r'n'b", "rhythm and blues", "soul", "neo soul", "neo-soul", "motown", "gospel", "quiet storm", "new jack swing"]),
        ("disco", ["disco", "nu disco", "nu-disco", "funk", "boogie", "p-funk", "go-go"]),
        ("jazz", ["jazz", "swing", "bebop", "bossa nova", "fusion", "blues", "big band", "smooth jazz", "acid jazz"]),
        ("classical", ["classical", "baroque", "opera", "orchestral", "symphony", "symphonic", "chamber", "choral", "contemporary classical", "minimalism"]),
        ("country", ["country", "folk", "americana", "bluegrass", "singer-songwriter", "acoustic", "alt-country"]),
        ("latin", ["latin", "reggaeton", "salsa", "bachata", "cumbia", "samba", "bossa nova", "merengue", "tango", "latin pop", "mpb"]),
        ("reggae", ["reggae", "dancehall", "dub", "ska", "rocksteady", "roots reggae"]),
        ("world", ["world", "afrobeat", "afrobeats", "afro", "african", "highlife", "fado", "flamenco", "celtic", "bollywood", "arabic", "turkish", "balkan"]),
        ("soundtrack", ["soundtrack", "score", "film", "video game", "game", "anime", "musical", "ost", "cinematic"]),
    ]

    /// The families' words as whole-word patterns.
    private static let patterns: [(String, [NSRegularExpression])] = all.map { f in
        (f.id, f.words.compactMap { try? NSRegularExpression(pattern: #"(^|[^\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: $0) + #"($|[^\p{L}\p{N}])"#) })
    }
    nonisolated(unsafe) private static var cache: [String: [String]] = [:]
    private static let lock = NSLock()

    /// The families a genre tag belongs to, in the families' order.
    static func families(of tag: String) -> [String] {
        let t = tag.lowercased().trimmingCharacters(in: .whitespaces)
        lock.lock()
        if let c = cache[t] { lock.unlock(); return c }
        lock.unlock()
        let range = NSRange(t.startIndex..., in: t)
        let out = patterns.filter { $0.1.contains { $0.firstMatch(in: t, range: range) != nil } }.map(\.0)
        lock.lock()
        cache[t] = out
        lock.unlock()
        return out
    }

    static func isFamily(_ id: String) -> Bool { all.contains { $0.id == id } }

    /// The first of a track's genre tags that a goal wants (by tag or family), or nil.
    static func fit(_ have: [String], genres: [String], families: [String]) -> String? {
        for w in genres {
            for h in have where h.caseInsensitiveCompare(w) == .orderedSame || h.lowercased().contains(w.lowercased()) { return h }
        }
        for h in have where Self.families(of: h).contains(where: families.contains) { return h }
        return nil
    }
}

/// Camelot keys: how well two mix, and a key shifted by semitones.
enum CamelotMatch {
    static func parse(_ s: String?) -> (Int, Character)? {
        guard let s, s.count >= 2, let n = Int(s.dropLast()), (1...12).contains(n), let l = s.last, l == "A" || l == "B" else { return nil }
        return (n, l)
    }

    static func shift(_ code: String, _ semitones: Int) -> String {
        guard semitones != 0, let (n, l) = parse(code) else { return code }
        return "\(((n - 1 + 7 * semitones) % 12 + 12) % 12 + 1)\(l)"
    }

    /// 1 same key, 0.9 next on the wheel, 0.85 relative, 0.6 energy boost (loose), 0.3 any (free),
    /// −1 a clash (strict), else 0.1; and why.
    static func match(_ a: String, _ b: String, rule: String) -> (Double, String?) {
        guard let (na, la) = parse(a), let (nb, lb) = parse(b) else { return (0.4, nil) }
        let step = ((nb - na) % 12 + 12) % 12
        if na == nb && la == lb { return (1, "Same key (\(b))") }
        if la == lb && (step == 1 || step == 11) { return (0.9, "In key (\(b))") }
        if na == nb { return (0.85, "Relative key (\(b))") }
        if rule == "free" { return (0.3, nil) }
        if rule == "loose" && la == lb && (step == 2 || step == 7) { return (0.6, "Energy boost key (\(b))") }
        if rule == "strict" { return (-1, nil) }
        return (0.1, nil)
    }
}

/// An artist as songs compare them ("The X feat. Y" is "x").
private func artistKey(_ a: String) -> String { SongKey(title: "", artist: a).artist }

extension LocalLibrary {
    /// What to play next from this Mac's library, scored as the server scores its own (DJ-9):
    /// tempo 25 %, key 20 %, energy 20 %, sound 20 % and habit 5 %, then the goal's genres,
    /// years and vocals. `current` may be a Marquee track (its tempo, key and energy count; its
    /// sound isn't known here).
    func suggest(current cur: DJTrack?, currentSound: [Float]?, set: [Int64], recent: [Int64], banned: [Int64], goal: DJGoal?, count: Int,
                 like: [Int64], avoid: [Int64], keyShift: Bool, currentShift: Int, known: (Int64) -> DJTrack?,
                 coPlay: (Int64, Int64) -> Double) -> [DJSuggestion] {
        let count = count <= 0 || count > 50 ? 10 : count
        let g = goal ?? DJGoal()
        let wantGenres = g.genres ?? [], wantFamilies = (g.families ?? []).map(\.rawValue)
        var skip = Set<Int64>()
        var songs = SongSet()
        for id in set + recent + banned + [cur?.id].compactMap({ $0 }) {
            skip.insert(id)
            if let t = track(id) { songs.insert(SongKey(title: t.title, artist: t.artist)) } else if let t = known(id) { songs.insert(SongKey(title: t.title, artist: t.artist), recording: t.musicBrainzId) }
        }
        if let cur { songs.insert(SongKey(title: cur.title, artist: cur.artist), recording: cur.musicBrainzId) }
        var recentArtists = Set<String>()
        for id in set.suffix(3) { if let a = track(id)?.artist ?? known(id)?.artist { recentArtists.insert(artistKey(a)) } }
        if let a = cur?.artist { recentArtists.insert(artistKey(a)) }
        recentArtists.remove("")
        var target = cur?.energy ?? 0.5
        if let e = g.energy { target = e }
        switch g.direction {
        case .up?: target += 0.1
        case .down?: target -= 0.1
        default: break
        }
        target = max(0, min(1, target))
        let likeVecs = like.compactMap { track($0)?.sound }, avoidVecs = avoid.compactMap { track($0)?.sound }
        func closest(_ v: [Float], _ to: [[Float]]) -> Double { to.compactMap { similarity(v, $0) }.max() ?? 0 }
        let curKey = cur?.camelot.map { CamelotMatch.shift($0, currentShift) } ?? ""
        let keyRule = g.keyChanges?.rawValue ?? "loose"
        var out: [(LocalTrack, Double, [String], Int)] = []
        for c in tracks {
            guard c.canPlay, let bpm = c.bpm, bpm > 0, !skip.contains(c.id) else { continue }
            if songs.contains(SongKey(title: c.title, artist: c.artist)) { continue }
            if let v = g.bpmMin, v > 0, bpm < v { continue }
            if let v = g.bpmMax, v > 0, bpm > v { continue }
            let wantsGenre = !wantGenres.isEmpty || !wantFamilies.isEmpty
            var fit: String?
            if wantsGenre {
                fit = GenreFamilies.fit(c.genres, genres: wantGenres, families: wantFamilies)
                if fit == nil && g.genresOnly == true { continue }
            }
            var score = 0.0
            var why: [String] = []
            var shift = 0
            // Tempo (25 %).
            if let cb = cur?.bpm, cb > 0 {
                var best = Double.infinity
                for m in [1.0, 2, 0.5] { let ch = bpm * m / cb - 1; if abs(ch) < abs(best) { best = ch } }
                guard abs(best) <= 0.06 else { continue }
                score += 0.25 * (1 - abs(best) / 0.06)
                let pct = Int((best * 100).rounded())
                why.append(pct == 0 ? "Same tempo" : pct > 0 ? "+\(pct)% tempo" : "−\(-pct)% tempo")
            } else {
                score += 0.15
            }
            // Key (20 %).
            if cur != nil, !curKey.isEmpty, let ck = c.camelot {
                var (k, kr) = CamelotMatch.match(curKey, ck, rule: keyRule)
                if keyShift && k < 0.85 {
                    for sh in [1, -1] {
                        let shifted = CamelotMatch.shift(ck, sh)
                        let (ks, _) = CamelotMatch.match(curKey, shifted, rule: keyRule)
                        if ks >= 0.85 && ks - 0.15 > k {
                            k = ks - 0.15
                            shift = sh
                            kr = sh > 0 ? "In key a semitone up (\(shifted))" : "In key a semitone down (\(shifted))"
                            break
                        }
                    }
                }
                if k < 0 { continue }
                score += 0.2 * k
                if let kr { why.append(kr) }
            } else {
                score += 0.08
            }
            // Energy (20 %).
            let e = c.rawEnergy.map(level) ?? 0.5
            score += 0.2 * max(0, 1 - abs(e - target) / 0.3)
            if let ce = cur?.energy {
                let d = e - ce
                why.append(d > 0.08 ? "Lifts the energy" : d < -0.08 ? "Brings the energy down" : "Keeps the energy")
            }
            // Sound and habit (25 %).
            if let cv = currentSound, let v = c.sound, let sim = similarity(cv, v) {
                score += 0.2 * max(0, (sim - 0.5) / 0.5)
                if sim > 0.8 { why.append("Sounds alike") }
            }
            if let cid = cur?.id {
                let cp = coPlay(cid, c.id)
                if cp > 0 {
                    score += 0.05 * min(1, cp)
                    why.append("Often played together")
                }
            }
            if (!likeVecs.isEmpty || !avoidVecs.isEmpty), let v = c.sound {
                let l = closest(v, likeVecs)
                if l > 0.5 {
                    score += 0.15 * (l - 0.5) / 0.5
                    if l > 0.8 { why.append("Like the tracks you asked for more of") }
                }
                let a = closest(v, avoidVecs)
                if a > 0.6 { score -= 0.2 * (a - 0.6) / 0.4 }
            }
            // The goal, and a nudge to analysed tracks.
            if wantsGenre {
                if let fit { score += 0.12; why.append("Fits \(fit)") } else { score -= 0.12 }
            }
            if (g.yearFrom ?? 0) > 0 || (g.yearTo ?? 0) > 0 {
                if let y = c.year, y > 0, (g.yearFrom ?? 0) == 0 || y >= g.yearFrom!, (g.yearTo ?? 0) == 0 || y <= g.yearTo! { score += 0.04 } else { score -= 0.05 }
            }
            switch g.vocals {
            case .fewer?: score -= 0.05 * (c.vocal ?? 0)
            case .more?: score += 0.05 * (c.vocal ?? 0)
            default: break
            }
            if c.status == .ready { score += 0.03 }
            if recentArtists.contains(artistKey(c.artist)) { score -= 0.3 }
            out.append((c, score, why, shift))
        }
        out.sort { $0.1 > $1.1 }
        return out.prefix(count).map { c, s, why, shift in
            DJSuggestion(track: djTrack(c), score: (s * 1000).rounded() / 1000, keyShift: shift == 0 ? nil : shift, reasons: why)
        }
    }
}

/// A set's goals from what a person asked for, worked out by the Mac's own language model
/// (Apple Intelligence, macOS 26) when no Marquee server's AI is at hand (DJ-11).
enum LocalPlanner {
    static let system = """
    You plan DJ sets. Turn the person's request into goals for the set.
    - durationMinutes: how long the set should run (default 60; keep what the set has already played in mind).
    - arc: 3 to 8 points {minute, energy}, energy from 0 (calm) to 1 (peak), covering minute 0 to durationMinutes. "Warm-up" starts low and rises slowly; "peak time" stays high; "cool down" falls.
    - bpmMin, bpmMax: the tempo range (0 when the request doesn't limit it).
    - genres: only genres from the library's list that fit the request (empty when any will do).
    - families: broad styles the request names, from: electronic, pop, rock, hiphop, rnb, disco, jazz, classical, country, latin, reggae, world, soundtrack (empty when none).
    - genresOnly: true when the request asks for only those genres or styles ("electronic only", "just hip-hop").
    - yearFrom, yearTo: the era asked for (0 when none), e.g. "90s" is 1990 to 1999.
    - vocals: "any", "fewer" or "more".
    - keyChanges: "strict" for smooth harmonic mixing, "loose" to allow energy-boost key changes, "free" when keys don't matter.
    - explanation: one or two short sentences telling the person how you understood the request.
    """

    /// Whether the Mac's model can be used now.
    static var available: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) { return SystemLanguageModel.default.availability == .available }
        #endif
        return false
    }

    /// Why it can't, for the person.
    static var unavailableReason: String {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return ""
            case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in System Settings to ask for sets in words."
            case .unavailable(.modelNotReady): return "Apple Intelligence is still getting ready on this Mac. Try again in a while."
            case .unavailable(.deviceNotEligible): return "This Mac can't run Apple Intelligence, so sets can't be asked for in words without a Marquee server."
            default: return "Apple Intelligence isn't available."
            }
        }
        #endif
        return "Asking for a set in words needs macOS 26 with Apple Intelligence, or a Marquee server with AI."
    }

    static func plan(_ text: String, playedMinutes: Int, setCount: Int, libraryGenres: [String]) async throws -> DJPlan {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            guard SystemLanguageModel.default.availability == .available else { throw DJError(unavailableReason) }
            let session = LanguageModelSession(instructions: system)
            let prompt = "Request: \(text.prefix(500))\nThe set has played \(playedMinutes) minutes (\(setCount) tracks).\nGenres in the library: \(libraryGenres.prefix(60).joined(separator: ", "))"
            let r = try await session.respond(to: prompt, generating: PlanAnswer.self)
            return clean(r.content, library: libraryGenres)
        }
        #endif
        throw DJError(unavailableReason)
    }

    #if canImport(FoundationModels)
    @available(macOS 26, *)
    @Generable
    struct PlanAnswer {
        @Generable
        struct Point {
            var minute: Int
            @Guide(description: "0 calm to 1 peak")
            var energy: Double
        }
        var durationMinutes: Int
        @Guide(description: "3 to 8 points from minute 0 to durationMinutes")
        var arc: [Point]
        var bpmMin: Double
        var bpmMax: Double
        var genres: [String]
        var families: [String]
        var genresOnly: Bool
        var yearFrom: Int
        var yearTo: Int
        @Guide(description: "any, fewer or more")
        var vocals: String
        @Guide(description: "strict, loose or free")
        var keyChanges: String
        var explanation: String
    }

    /// The model's answer kept in range, as the server's cleanPlan does.
    @available(macOS 26, *)
    static func clean(_ a: PlanAnswer, library: [String]) -> DJPlan {
        var dur = a.durationMinutes
        if dur < 10 || dur > 480 { dur = 60 }
        var arc = a.arc.filter { $0.minute >= 0 && $0.minute <= dur && !$0.energy.isNaN }
            .map { DJPlan.ArcPayloadPayload(minute: $0.minute, energy: max(0, min(1, $0.energy))) }
            .sorted { $0.minute < $1.minute }
        if arc.isEmpty { arc = [.init(minute: 0, energy: 0.4), .init(minute: dur / 2, energy: 0.7), .init(minute: dur, energy: 0.5)] }
        var bmin = a.bpmMin, bmax = a.bpmMax
        if bmin < 60 || bmin > 200 { bmin = 0 }
        if bmax < 60 || bmax > 200 || (bmin > 0 && bmax < bmin) { bmax = 0 }
        var have: [String: String] = [:]
        for g in library { have[g.lowercased()] = g }
        let genres = a.genres.compactMap { have[$0.lowercased().trimmingCharacters(in: .whitespaces)] }
        var yf = a.yearFrom, yt = a.yearTo
        if yf < 1900 || yf > 2100 { yf = 0 }
        if yt < 1900 || yt > 2100 || (yf > 0 && yt < yf) { yt = 0 }
        var families: [GenreFamily] = []
        for n in a.families + a.genres {
            var id = n.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "-", with: "")
            if id == "r&b" { id = "rnb" }
            if let f = GenreFamily(rawValue: id), !families.contains(f) { families.append(f) }
        }
        var goal = DJGoal(bpmMin: bmin > 0 ? bmin : nil, bpmMax: bmax > 0 ? bmax : nil, genres: genres.isEmpty ? nil : genres,
                          families: families.isEmpty ? nil : families, genresOnly: a.genresOnly, yearFrom: yf > 0 ? yf : nil, yearTo: yt > 0 ? yt : nil,
                          vocals: DJGoal.VocalsPayload(rawValue: a.vocals) ?? .any, keyChanges: DJGoal.KeyChangesPayload(rawValue: a.keyChanges) ?? .loose)
        if genres.isEmpty && families.isEmpty { goal.genresOnly = false }
        return DJPlan(arc: arc, durationMinutes: dur, goal: goal, explanation: a.explanation.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    #endif
}
