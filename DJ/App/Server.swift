import DJEngine
import Foundation
import MarqueeAPI
import MarqueeKit

typealias DJTrack = Components.Schemas.DjTrack
typealias DJStatus = Components.Schemas.DjStatus
typealias DJDetail = Components.Schemas.DjTrackDetail
typealias DJCues = Components.Schemas.DjCues
typealias DJCue = Components.Schemas.DjCue
typealias DJGoal = Components.Schemas.DjGoal
typealias DJPlan = Components.Schemas.DjPlan
typealias DJSuggestion = Components.Schemas.DjSuggestion
typealias TrackQuery = Operations.DjTracks.Input.Query
typealias DJGenres = Components.Schemas.DjGenres
typealias GenreFamily = Components.Schemas.DjGenreFamilyId

extension GenreFamily {
    var name: String {
        switch self {
        case .electronic: "Electronic"
        case .pop: "Pop"
        case .rock: "Rock"
        case .hiphop: "Hip-hop"
        case .rnb: "R&B & soul"
        case .disco: "Disco & funk"
        case .jazz: "Jazz & blues"
        case .classical: "Classical"
        case .country: "Country & folk"
        case .latin: "Latin"
        case .reggae: "Reggae"
        case .world: "World"
        case .soundtrack: "Soundtrack"
        }
    }
}

struct DJError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// The DJ endpoints (DJ-3, DJ-6, DJ-9, DJ-11).
@MainActor
extension AppSession {
    private var dj: Client {
        get throws {
            guard let client else { throw DJError("Not connected to the server.") }
            return client
        }
    }

    func djStatus() async throws -> DJStatus {
        switch try await dj.djStatus() {
        case let .ok(ok): return try ok.body.json
        case let .undocumented(code, _) where code == 404:
            throw DJError("\(server?.name ?? "This server") doesn't have the DJ app yet. Update Marquee on the server to 1.14 or later, then check again.")
        default: throw DJError("The server didn't answer as expected.")
        }
    }

    func djTracks(_ q: TrackQuery) async throws -> (items: [DJTrack], total: Int) {
        switch try await dj.djTracks(query: q) {
        case let .ok(ok):
            let page = try ok.body.json
            return (page.items, page.total)
        case let .forbidden(e): throw DJError((try? e.body.json.message) ?? "The DJ app can't be used with this server.")
        default: throw DJError("The server didn't answer as expected.")
        }
    }

    func djTrack(_ id: Int64) async throws -> DJDetail {
        switch try await dj.djTrack(path: .init(itemId: id)) {
        case let .ok(ok): return try ok.body.json
        case .notFound: throw DJError("That track isn't on the server any more.")
        case let .forbidden(e): throw DJError((try? e.body.json.message) ?? "The DJ app can't be used with this server.")
        default: throw DJError("The server didn't answer as expected.")
        }
    }

    @discardableResult
    func saveCues(_ id: Int64, _ cues: DJCues) async throws -> DJCues {
        switch try await dj.saveDjCues(path: .init(itemId: id), body: .json(cues)) {
        case let .ok(ok): return try ok.body.json
        case let .badRequest(e): throw DJError((try? e.body.json.message) ?? "Those cues couldn't be saved.")
        default: throw DJError("Those cues couldn't be saved.")
        }
    }

    func prioritize(_ ids: [Int64]) async {
        guard !ids.isEmpty else { return }
        _ = try? await dj.prioritizeDjAnalysis(body: .json(.init(itemIds: Array(ids.prefix(100)))))
    }

    /// The library's genres and families; nil from servers before 1.14.1.
    func djGenres() async -> DJGenres? {
        guard case let .ok(ok) = try? await dj.djGenres() else { return nil }
        return try? ok.body.json
    }

    func suggest(current: Int64?, set: [Int64], recent: [Int64], banned: [Int64], goal: DJGoal?, count: Int = 12,
                 like: [Int64] = [], avoid: [Int64] = [], keyShift: Bool = false, currentShift: Int = 0) async throws -> [DJSuggestion] {
        let body = Components.Schemas.DjSuggestRequest(current: current, set: set, recent: Array(recent.prefix(2000)), banned: banned,
                                                       like: like.isEmpty ? nil : Array(like.suffix(50)), avoid: avoid.isEmpty ? nil : Array(avoid.suffix(50)),
                                                       keyShift: keyShift ? true : nil, currentShift: currentShift == 0 ? nil : currentShift,
                                                       goal: goal, count: count)
        return try await dj.suggestDjTracks(body: .json(body)).ok.body.json.items
    }

    func plan(_ text: String, playedMinutes: Int, set: [Int64]) async throws -> DJPlan {
        switch try await dj.planDjSet(body: .json(.init(text: text, playedMinutes: playedMinutes, set: set))) {
        case let .ok(ok): return try ok.body.json
        case let .serviceUnavailable(e): throw DJError((try? e.body.json.message) ?? "The AI service isn't available.")
        default: throw DJError("The server didn't answer as expected.")
        }
    }

    /// Counts a play once a track has been heard to its end or mixed out (the server's history).
    func reportPlay(_ id: Int64, positionMs: Int64, finished: Bool) async {
        _ = try? await client?.syncProgress(path: .init(itemId: id), body: .json(.init(positionMs: positionMs, watched: finished, playedAt: Date())))
    }
}

extension DJTrack {
    var isAnalysed: Bool { analysis == .ready }
    var durationSeconds: Double { Double(durationMs) / 1000 }
    var displayBPM: String { bpm.map { String(format: "%.1f", $0) } ?? "—" }
    var energyLevel: Int? { energy.map { max(1, min(10, Int(($0 * 10).rounded(.up)))) } }

    /// A rough analysis from the list (tempo, key) until the full one arrives.
    var roughAnalysis: TrackAnalysis {
        TrackAnalysis(bpm: bpm, grid: nil, camelot: camelot, energy: energy, estimated: true)
    }
}

extension DJDetail {
    /// The engine's view of the analysis, with the person's grid nudge.
    /// The server's beat grid, without the person's corrections (nil until analysed).
    var analysedGrid: BeatGrid? {
        guard value1.analysis == .ready, let g = value2.beatGrid else { return nil }
        return BeatGrid(firstBeat: g.firstBeatMs / 1000, firstDownbeat: g.firstDownbeatMs / 1000, beatsPerBar: g.beatsPerBar,
                        segments: g.segments.map { .init(start: Double($0.startMs) / 1000, bpm: $0.bpm) })
    }

    var analysis: TrackAnalysis {
        let v = value2
        let personBPM = v.cues?.gridBpm
        let grid = BeatGrid.corrected(analysedGrid, bpm: personBPM, downbeat: v.cues?.gridDownbeatMs.map { $0 / 1000 },
                                      offset: (v.cues?.gridOffsetMs ?? 0) / 1000)
        let sections: [Section] = (v.sections ?? []).compactMap { s in
            guard let k = Section.Kind(rawValue: s.kind.rawValue) else { return nil }
            return Section(start: Double(s.startMs) / 1000, end: Double(s.endMs) / 1000, kind: k, bars: s.bars)
        }
        var points: [String: Double] = [:]
        for p in v.cuePoints ?? [] { points[p.kind.rawValue] = Double(p.ms) / 1000 }
        return TrackAnalysis(bpm: personBPM ?? value1.bpm, grid: grid, camelot: value1.camelot, energy: value1.energy,
                             sections: sections, vocals: (v.vocals ?? []).map { Span(start: Double($0.startMs) / 1000, end: Double($0.endMs) / 1000) },
                             cuePoints: points, energyCurve: (v.energyCurve ?? []).map(Float.init),
                             estimated: value1.analysis != .ready && personBPM == nil)
    }
}

/// Camelot wheel colours (each key always shown with its code too).
/// Whole tracks downloaded to a local cache, so a playing deck never depends on the network
/// (DJ-5). The originals are stored as they arrive and never changed.
@MainActor
final class TrackCache {
    static let shared = TrackCache()

    let dir: URL
    /// Gigabytes the cache may use (settings).
    var limitGB: Double {
        get { UserDefaults.standard.object(forKey: "cacheLimitGB") as? Double ?? 20 }
        set { UserDefaults.standard.set(newValue, forKey: "cacheLimitGB"); trim() }
    }

    private var inFlight: [Int64: Task<URL, Error>] = [:]
    private(set) var progress: [Int64: Double] = [:]

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        dir = base.appending(path: "app.marquee.DJ/audio", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func file(for t: DJTrack) -> URL {
        let ext: String = switch t.format.lowercased() {
        case "mp3": "mp3"
        case "flac": "flac"
        case "wav": "wav"
        case "aiff": "aiff"
        default: "m4a"
        }
        return dir.appending(path: "\(t.id)-\(t.fileId ?? 0).\(ext)")
    }

    /// A track on this Mac plays from its own file (nothing is copied).
    private func localFile(_ t: DJTrack) -> URL? {
        guard t.id < 0, let u = URL(string: t.audioUrl), u.isFileURL else { return nil }
        return u
    }

    func cached(_ t: DJTrack) -> URL? {
        if let u = localFile(t) { return FileManager.default.fileExists(atPath: u.path) ? u : nil }
        let f = file(for: t)
        return FileManager.default.fileExists(atPath: f.path) ? f : nil
    }

    /// The track's file, downloading it first if needed.
    func fetch(_ t: DJTrack, session: AppSession) async throws -> URL {
        if let u = localFile(t) {
            guard FileManager.default.fileExists(atPath: u.path) else { throw DJError("\(t.title)'s file isn't at \(u.path) any more.") }
            guard t.playable else { throw DJError("The DJ app can't play \(t.format) files.") }
            return u
        }
        if let f = cached(t) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: f.path)
            return f
        }
        guard t.playable else { throw DJError("The DJ app can't play \(t.format) files.") }
        if let task = inFlight[t.id] { return try await task.value }
        guard let url = session.authorizedURL(t.audioUrl) else { throw DJError("Not connected to the server.") }
        let dest = file(for: t)
        let id = t.id
        progress[id] = 0
        let task = Task<URL, Error> {
            defer { self.inFlight[id] = nil; self.progress[id] = nil }
            let (tmp, response) = try await URLSession.shared.download(from: url, delegate: ProgressDelegate { p in
                Task { @MainActor in self.progress[id] = p }
            })
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw DJError((response as? HTTPURLResponse)?.statusCode == 415 ? "The DJ app can't play this format." : "The track couldn't be downloaded.")
            }
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            self.trim()
            return dest
        }
        inFlight[id] = task
        return try await task.value
    }

    /// Keeps the cache under its limit, oldest-used first.
    func trim() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return }
        var items = files.compactMap { f -> (URL, Int, Date)? in
            guard let v = try? f.resourceValues(forKeys: Set(keys)) else { return nil }
            return (f, v.fileSize ?? 0, v.contentModificationDate ?? .distantPast)
        }
        var total = items.reduce(0) { $0 + $1.1 }
        let limit = Int(limitGB * 1_000_000_000)
        items.sort { $0.2 < $1.2 }
        for (f, size, _) in items where total > limit {
            try? FileManager.default.removeItem(at: f)
            total -= size
        }
    }

    var usedBytes: Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    func clear() {
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
}

private final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let onProgress: @Sendable (Double) -> Void
    init(_ p: @escaping @Sendable (Double) -> Void) { onProgress = p }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesExpectedToWrite > 0 { onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }
}
