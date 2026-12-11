import AVFoundation
import DJEngine
import Foundation
import Observation

/// Stems for the tracks a mix is about to play (DJ-10), separated on this Mac, never on the
/// server: the tracks on the decks first, then those Autopilot has lined up. They're held in
/// memory while they're wanted and, depending on the setting, kept on disk until the app quits
/// or in a folder of the person's choosing.
@MainActor @Observable
final class StemsModel {
    enum Keep: String, CaseIterable, Identifiable {
        case memory, untilQuit, folder
        var id: String { rawValue }
        var name: String {
            switch self {
            case .memory: "Only while they're needed"
            case .untilQuit: "Until Marquee DJ quits"
            case .folder: "In a folder"
            }
        }
    }

    enum State: Equatable {
        case waiting, separating(Double), loading, ready, failed(String)
    }

    @ObservationIgnored unowned let app: AppModel

    /// Whether the app makes stems at all.
    var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "stems.enabled")
            if enabled { app.decks.forEach(want) } else { stopAll() }
        }
    }
    var keep: Keep {
        didSet { UserDefaults.standard.set(keep.rawValue, forKey: "stems.keep"); if keep != .untilQuit { clearSession() } }
    }
    /// The folder stems are kept in (Keep.folder), and how big they may get there.
    var folder: URL? {
        didSet { UserDefaults.standard.set(folder?.path, forKey: "stems.folder") }
    }
    var folderLimitGB: Double {
        didSet { UserDefaults.standard.set(folderLimitGB, forKey: "stems.folderLimitGB"); trimFolder() }
    }
    /// Whether this copy of the app has the separation model.
    let available: Bool
    private(set) var states: [Int64: State] = [:]
    /// How long the last separation took, against the track's length.
    private(set) var lastSpeed: Double?
    /// A whole set's stems being made ahead (kept on disk): how far it has got.
    private(set) var setProgress: (done: Int, total: Int)?
    /// The tracks of the last set whose stems were all made, to show it's ready.
    private(set) var setReady: [Int64] = []
    @ObservationIgnored private var setIDs: [Int64] = []
    @ObservationIgnored private var setFailed = false

    private struct Job {
        let id: Int64
        let key: String
        let audio: TrackAudio
        var priority: Int
    }

    @ObservationIgnored private var ready: [Int64: StemAudio] = [:]
    @ObservationIgnored private var used: [Int64: Date] = [:]
    @ObservationIgnored private var keys: [Int64: String] = [:]
    @ObservationIgnored private var jobs: [Job] = []
    @ObservationIgnored private var setQueue: [Int64] = []
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var separator: StemSeparator?
    @ObservationIgnored private let modelURL = Bundle.main.url(forResource: "HTDemucs", withExtension: "mlmodelc")
    /// Stems kept in memory beyond those wanted, at most.
    private let memoryBudget = 3_000_000_000
    private let sessionDir: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "app.marquee.DJ/stems", directoryHint: .isDirectory)

    init(app: AppModel) {
        self.app = app
        let d = UserDefaults.standard
        enabled = d.object(forKey: "stems.enabled") as? Bool ?? true
        keep = Keep(rawValue: d.string(forKey: "stems.keep") ?? "") ?? .untilQuit
        folder = d.string(forKey: "stems.folder").map { URL(fileURLWithPath: $0, isDirectory: true) }
        folderLimitGB = d.object(forKey: "stems.folderLimitGB") as? Double ?? 20
        available = modelURL != nil
        clearSession() // whatever the last run left
    }

    var isOn: Bool { enabled && available }

    func state(_ id: Int64?) -> State? { id.flatMap { states[$0] } }

    // MARK: Where tracks are sung

    /// Where each track with stems is sung, from its vocal stem: much finer than the server's
    /// analysis, so mashups and vocal swaps use it once the stems are made.
    @ObservationIgnored private var vocalSpans: [Int64: [Span]] = [:]
    @ObservationIgnored private var findingVocals: Set<Int64> = []

    /// Where a track is sung, from its stems, if they're ready and it's been worked out (it
    /// starts now otherwise, off the main thread, and is there a moment later).
    func vocals(_ id: Int64, grid: BeatGrid?) -> [Span]? {
        if let v = vocalSpans[id] { return v }
        guard let grid, let s = ready[id], !findingVocals.contains(id) else { return nil }
        findingVocals.insert(id)
        Task {
            let v = await Task.detached(priority: .userInitiated) { s.vocalSpans(grid: grid) }.value
            findingVocals.remove(id)
            if ready[id] === s {
                vocalSpans[id] = v
                if AppModel.isLocal(id) { app.local.setVocals(id, spans: v) }
            }
        }
        return nil
    }

    /// A track's stems, once they're made.
    func audio(_ id: Int64) -> StemAudio? { ready[id] }

    /// A track's analysis with where it's sung from its stems, once they're ready.
    func analysis(_ a: TrackAnalysis, of id: Int64?) -> TrackAnalysis {
        guard let id, !a.estimated, let v = vocals(id, grid: a.grid) else { return a }
        var x = a
        x.vocals = v
        return x
    }

    // MARK: Asking for stems

    /// A deck has a track: its stems first.
    func want(_ d: DeckModel) {
        guard isOn, let t = d.track, let audio = d.deck.track else { return }
        request(t, audio: audio, priority: 0)
    }

    /// A track coming up (Autopilot's queue): after the decks', in order.
    func prepare(_ t: DJTrack, audio: TrackAudio, order: Int) {
        guard isOn else { return }
        request(t, audio: audio, priority: 1 + order)
    }

    private func request(_ t: DJTrack, audio: TrackAudio, priority: Int) {
        let key = "\(t.id)-\(t.fileId ?? 0)"
        keys[t.id] = key
        used[t.id] = Date()
        if let s = ready[t.id], s.frames == audio.frames, s.sampleRate == audio.sampleRate {
            attach(t.id)
            return
        }
        if let i = jobs.firstIndex(where: { $0.id == t.id }) {
            jobs[i].priority = min(jobs[i].priority, priority)
        } else if states[t.id] != .loading, !isSeparating(t.id) {
            jobs.append(Job(id: t.id, key: key, audio: audio, priority: priority))
            states[t.id] = .waiting
        }
        run()
    }

    /// Whether a set's stems can be made ahead: only when they're kept on disk.
    var canPrepareSet: Bool { isOn && (keep == .untilQuit || keep == .folder && folder != nil) }

    /// Makes the stems for every track of a set, one after another after anything a deck or
    /// Autopilot needs, and keeps them on disk (not in memory), so the set has them at once.
    func prepareSet(_ ids: [Int64]) {
        guard canPrepareSet else { return }
        var seen = Set<Int64>()
        setQueue = ids.filter { seen.insert($0).inserted }
        setIDs = ids
        setFailed = false
        setReady = []
        setProgress = (0, setQueue.count)
        run()
    }

    func stopSet() {
        setQueue.removeAll()
        setProgress = nil
        setReady = []
    }

    private func prepareForSet(_ id: Int64) async {
        defer {
            if let p = setProgress {
                if p.done + 1 >= p.total {
                    setProgress = nil
                    if !setFailed { setReady = setIDs }
                } else {
                    setProgress = (p.done + 1, p.total)
                }
            }
        }
        var track = app.knownTrack(id)
        if track == nil { track = try? await app.djTrack(id).value1 }
        guard let t = track, t.playable, canPrepareSet else { setFailed = true; return }
        let key = "\(t.id)-\(t.fileId ?? 0)"
        if storedDir(key) != nil || ready[id] != nil { return }
        do {
            let url = try await TrackCache.shared.fetch(t, session: app.session)
            let sr = app.engine.sampleRate
            let audio = try await Task.detached(priority: .utility) { try TrackAudio.decode(url: url, sampleRate: sr) }.value
            keys[id] = key
            await handle(Job(id: id, key: key, audio: audio, priority: 1000))
            if case .failed = states[id] { setFailed = true }
            // On disk now; memory is for what's playing.
            if !wanted.contains(id) { ready[id] = nil; states[id] = nil; vocalSpans[id] = nil }
        } catch {
            setFailed = true
            app.message("Stems for \(t.title): \(error.localizedDescription)")
        }
    }

    private func isSeparating(_ id: Int64) -> Bool {
        if case .separating = states[id] { return true }
        return false
    }

    /// The tracks whose stems are wanted now: on a deck, or lined up by Autopilot.
    private var wanted: Set<Int64> {
        var w = Set(app.decks.compactMap { $0.track?.id })
        w.formUnion(app.autopilot.preparedIDs)
        return w
    }

    // MARK: Separating

    private func run() {
        guard worker == nil, isOn else { return }
        worker = Task { [weak self] in
            while let self {
                if let job = self.nextJob() { await self.handle(job); continue }
                // Nothing a deck or Autopilot needs: the next track of a set being prepared.
                guard self.isOn, !self.setQueue.isEmpty else { break }
                await self.prepareForSet(self.setQueue.removeFirst())
            }
            self?.worker = nil
        }
    }

    private func nextJob() -> Job? {
        let w = wanted
        jobs.removeAll { job in
            guard !w.contains(job.id) else { return false }
            states[job.id] = nil
            return true
        }
        guard isOn, let i = jobs.indices.min(by: { jobs[$0].priority < jobs[$1].priority }) else { return nil }
        return jobs.remove(at: i)
    }

    private func handle(_ job: Job) async {
        // From disk if they were kept.
        if let dir = storedDir(job.key) {
            states[job.id] = .loading
            let audio = job.audio
            if let s = try? await Task.detached(priority: .userInitiated, operation: { try StemAudio.read(dir, like: audio) }).value {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dir.path)
                finished(job.id, s)
                return
            }
            try? FileManager.default.removeItem(at: dir)
        }
        guard let modelURL else { states[job.id] = .failed("No stems model in this copy of the app."); return }
        states[job.id] = .separating(0)
        let audio = job.audio, id = job.id
        let existing = separator
        let started = Date()
        do {
            let (sep, stems) = try await Task.detached(priority: .utility) { [weak self] in
                let sep = try existing ?? StemSeparator(modelURL: modelURL)
                let stems = try sep.separate(audio, progress: { p in
                    Task { @MainActor in if self?.isSeparating(id) == true { self?.states[id] = .separating(p) } }
                }, cancelled: { Task.isCancelled })
                return (sep, stems)
            }.value
            separator = sep
            lastSpeed = audio.duration / max(0.01, Date().timeIntervalSince(started))
            finished(id, stems)
            if let dir = keepDir(job.key) {
                let s = stems
                Task.detached(priority: .background) { [weak self] in
                    try? s.write(to: dir)
                    await self?.trimFolder()
                }
            }
        } catch {
            states[id] = .failed(error.localizedDescription)
            app.message("Stems: \(error.localizedDescription)")
        }
    }

    private func finished(_ id: Int64, _ s: StemAudio) {
        guard isOn else { states[id] = nil; return }
        ready[id] = s
        states[id] = .ready
        attach(id)
        evict()
    }

    /// Gives a track's stems to every deck it's on.
    private func attach(_ id: Int64) {
        guard let s = ready[id] else { return }
        for d in app.allDecks where d.track?.id == id {
            if let a = d.deck.track, a.frames == s.frames, a.sampleRate == s.sampleRate, d.deck.stems !== s {
                d.deck.setStems(s, for: a)
                if !d.analysis.estimated { _ = vocals(id, grid: d.analysis.grid) }
            }
        }
    }

    /// Stems not wanted go once memory passes the budget, the longest unused first.
    private func evict() {
        let w = wanted
        var total = ready.values.reduce(0) { $0 + $1.bytes }
        for id in ready.keys.sorted(by: { (used[$0] ?? .distantPast) < (used[$1] ?? .distantPast) }) where total > memoryBudget && !w.contains(id) {
            total -= ready[id]?.bytes ?? 0
            ready[id] = nil
            vocalSpans[id] = nil
            states[id] = nil
        }
    }

    private func stopAll() {
        jobs.removeAll()
        stopSet()
        worker?.cancel()
        worker = nil
        for d in app.allDecks { if let a = d.deck.track { d.deck.setStems(nil, for: a) } }
        ready.removeAll()
        states.removeAll()
        vocalSpans.removeAll()
    }

    // MARK: On disk

    /// Where a track's stems are written, if they're kept.
    private func keepDir(_ key: String) -> URL? {
        switch keep {
        case .memory: nil
        case .untilQuit: sessionDir.appending(path: key, directoryHint: .isDirectory)
        case .folder: folder?.appending(path: key, directoryHint: .isDirectory)
        }
    }

    private func storedDir(_ key: String) -> URL? {
        guard let dir = keepDir(key) else { return nil }
        let all = Stem.allCases.allSatisfy { FileManager.default.fileExists(atPath: dir.appending(path: StemAudio.file($0)).path) }
        return all ? dir : nil
    }

    /// Removes the stems kept until the app quits.
    func clearSession() {
        try? FileManager.default.removeItem(at: sessionDir)
    }

    /// Keeps the folder within its limit, removing the longest unused tracks' stems.
    func trimFolder() {
        guard keep == .folder, let folder else { return }
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles) else { return }
        func size(_ d: URL) -> Int {
            Stem.allCases.reduce(0) { $0 + ((try? fm.attributesOfItem(atPath: d.appending(path: StemAudio.file($1)).path)[.size] as? Int) ?? 0) }
        }
        let stemDirs = dirs.filter { $0.lastPathComponent.range(of: #"^\d+-\d+$"#, options: .regularExpression) != nil }
        var items = stemDirs.map { ($0, size($0), (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
        items.sort { $0.2 < $1.2 }
        var total = items.reduce(0) { $0 + $1.1 }
        let limit = Int(folderLimitGB * 1_000_000_000)
        for (d, s, _) in items where total > limit {
            try? fm.removeItem(at: d)
            total -= s
        }
    }

    /// Bytes the stems use on disk where they're kept.
    func diskUse() -> Int {
        let dir: URL? = keep == .folder ? folder : keep == .untilQuit ? sessionDir : nil
        guard let dir, let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var n = 0
        for case let u as URL in e where u.pathExtension == "flac" { n += (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return n
    }

    // MARK: What the stems were made from

    /// "Stems from FLAC, 44.1 kHz" or "Stems from MP3, about 320 kbps": stems are new audio
    /// and mustn't look better than the original.
    func source(_ t: DJTrack) -> String {
        let format = t.format.uppercased()
        guard let url = TrackCache.shared.cached(t), let f = try? AVAudioFile(forReading: url) else { return "Stems from \(format)" }
        let lossy = ["mp3", "aac", "m4a", "ogg", "opus"].contains(t.format.lowercased())
        if lossy, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, t.durationSeconds > 0 {
            let kbps = Double(size) * 8 / t.durationSeconds / 1000
            return "Stems from \(format), about \(Int((kbps / 32).rounded() * 32)) kbps"
        }
        return "Stems from \(format), \(String(format: "%g", f.fileFormat.sampleRate / 1000)) kHz"
    }
}
