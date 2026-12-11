import AppKit
import AVFoundation
import CoreServices
import DJEngine
import Foundation
import MarqueeAPI
import Observation

/// A track in the library on this Mac (DJ-5), kept with what the DJ analysis found.
struct LocalTrack: Codable, Identifiable, Hashable {
    enum Status: String, Codable { case pending, ready, failed }

    /// Negative, so it never meets a server's track ids.
    var id: Int64
    var path: String
    var size: Int64
    var modified: Date
    var added: Date
    var title: String
    var artist: String
    var album: String
    var albumArtist: String
    var genres: [String]
    var year: Int?
    var durationMs: Int64
    /// MP3, AAC, ALAC, FLAC, WAV, AIFF (or what the file is, when the app can't play it).
    var format: String
    var playable: Bool
    var bitrateKbps: Int?
    var sampleRate: Int?
    var bitDepth: Int?
    /// The album's artwork (a negative id), if it has any.
    var artwork: Int64?

    var status: Status = .pending
    var error: String?
    /// The analysis version it was analysed with (a new one analyses again).
    var version: String?
    var bpm: Double?
    var key: String?
    var camelot: String?
    var bpmConfidence: Double?
    var keyConfidence: Double?
    /// As measured (0–1); its level is its place among the library's.
    var rawEnergy: Double?
    /// The gain to −18 LUFS (dB).
    var gainDb: Double?
    /// The track's sound, for "sounds alike".
    var sound: [Float]?
    /// How much of it is sung (0–1), once its stems have been made.
    var vocal: Double?
    /// Where it's sung (seconds), heard in its vocal stem.
    var vocals: [Span]?

    var missing = false
    var plays = 0
    var lastPlayed: Date?

    var url: URL { URL(fileURLWithPath: path) }
    var canPlay: Bool { playable && !missing }
}

/// The music on this Mac: folders the person chose, scanned for audio files, their tags and
/// artwork read, and each analysed for DJing on this Mac (tempo and beat grid, key, energy,
/// sections, mix points, loudness, sound), as a Marquee server does for its library. Nothing
/// needs a server: with only this library the app works on its own (DJ-2, DJ-5).
@MainActor @Observable
final class LocalLibrary {
    nonisolated static let extensions: Set<String> = ["mp3", "m4a", "mp4", "aac", "flac", "wav", "aif", "aiff", "aifc", "caf"]

    /// The library is used (the person chose music on this Mac).
    var enabled = UserDefaults.standard.bool(forKey: "localLibrary") {
        didSet { UserDefaults.standard.set(enabled, forKey: "localLibrary"); if enabled { start() } else { stop() } }
    }
    /// Analyse new tracks as they're found (otherwise only tracks loaded on a deck or in a set).
    var analyseAll = UserDefaults.standard.object(forKey: "localAnalyseAll") as? Bool ?? true {
        didSet { UserDefaults.standard.set(analyseAll, forKey: "localAnalyseAll"); pump() }
    }
    /// How many tracks are analysed at once.
    var workers = max(1, min(4, UserDefaults.standard.object(forKey: "localWorkers") as? Int ?? max(1, ProcessInfo.processInfo.activeProcessorCount / 4))) {
        didSet { UserDefaults.standard.set(workers, forKey: "localWorkers"); pump() }
    }

    private(set) var folders: [String] = []
    /// Files the person took out of the library (scans leave them out).
    private(set) var excluded = Set<String>()
    private(set) var tracks: [LocalTrack] = [] { didSet { indexDirty = true; levelsDirty = true } }
    private(set) var scanning = false
    /// Files found on the last scan, and how many of them have been read.
    private(set) var scanFound = 0
    private(set) var scanRead = 0
    private(set) var lastScan: Date?
    /// Tracks being analysed now.
    private(set) var analysing: Set<Int64> = []
    /// Changes the list's views follow (a track added, analysed or edited).
    private(set) var revision = 0

    @ObservationIgnored private var byID: [Int64: Int] = [:]
    @ObservationIgnored private var byPath: [String: Int] = [:]
    @ObservationIgnored private var indexDirty = true
    @ObservationIgnored private var levelsDirty = true
    @ObservationIgnored private var sortedEnergies: [Double] = []
    @ObservationIgnored private var soundMean: [Float] = []
    @ObservationIgnored private var soundScale: [Float] = []
    @ObservationIgnored private var nextID: Int64 = -1
    @ObservationIgnored private var artworkIDs: [String: Int64] = [:]
    @ObservationIgnored private var priority: [Int64] = []
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var rescanAgain = false
    @ObservationIgnored private var watcher: FolderWatcher?
    /// Called when tracks are added, removed or analysed (the browser reloads).
    @ObservationIgnored var onChange: (() -> Void)?

    let dir: URL

    init() {
        dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "app.marquee.DJ/Library")
        for sub in ["analysis", "cues", "artwork"] {
            try? FileManager.default.createDirectory(at: dir.appending(path: sub), withIntermediateDirectories: true)
        }
        load()
        if enabled { start() }
    }

    // MARK: Storage

    private struct Stored: Codable {
        var nextID: Int64
        var folders: [String]
        var artworks: [String: Int64]
        var tracks: [LocalTrack]
        var excluded: [String]?
    }

    private var indexURL: URL { dir.appending(path: "library.json") }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL), let s = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        nextID = s.nextID
        folders = s.folders
        excluded = Set(s.excluded ?? [])
        artworkIDs = s.artworks
        tracks = s.tracks
        // An analysis cut short when the app quit starts again.
        for i in tracks.indices where tracks[i].status == .pending { tracks[i].error = nil }
    }

    /// Saves the library a moment after it changes (in the background: a big library's index
    /// is several megabytes).
    private func save() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            self.saveNow()
        }
    }

    func saveNow() {
        let s = Stored(nextID: nextID, folders: folders, artworks: artworkIDs, tracks: tracks, excluded: excluded.sorted())
        let url = indexURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(s) { try? data.write(to: url, options: .atomic) }
        }
    }

    private func changed(save: Bool = true) {
        revision += 1
        if save { self.save() }
        onChange?()
    }

    private func reindex() {
        guard indexDirty else { return }
        byID = [:]
        byPath = [:]
        for (i, t) in tracks.enumerated() { byID[t.id] = i; byPath[t.path] = i }
        indexDirty = false
    }

    func track(_ id: Int64) -> LocalTrack? {
        reindex()
        return byID[id].map { tracks[$0] }
    }

    private func update(_ id: Int64, _ body: (inout LocalTrack) -> Void) {
        reindex()
        guard let i = byID[id] else { return }
        var t = tracks[i]
        body(&t)
        tracks[i] = t
        indexDirty = false // the same ids and paths, unless body moved it (callers reindex then)
        levelsDirty = true
    }

    // MARK: Turning on and off

    private func start() {
        watch()
        rescan()
        pump()
    }

    private func stop() {
        watcher = nil
        scanTask?.cancel()
        scanning = false
        priority = []
    }

    // MARK: Folders

    func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add to Library"
        panel.message = "Choose folders with music. Folders inside them are included."
        guard panel.runModal() == .OK else { return }
        add(folders: panel.urls)
    }

    func add(folders urls: [URL]) {
        var added = false
        for u in urls {
            let p = u.standardizedFileURL.path
            // A folder already inside one in the library (or holding one) adds nothing new.
            if folders.contains(where: { p == $0 || p.hasPrefix($0 + "/") }) { continue }
            folders.removeAll { $0.hasPrefix(p + "/") }
            folders.append(p)
            added = true
        }
        guard added else { return }
        folders.sort()
        if !enabled { enabled = true } else { watch(); rescan() }
        save()
    }

    /// Takes a folder out of the library, with its tracks (their analyses and cues too).
    func remove(folder: String) {
        folders.removeAll { $0 == folder }
        let gone = tracks.filter { t in t.path.hasPrefix(folder + "/") && !folders.contains(where: { t.path.hasPrefix($0 + "/") }) }
        forget(gone.map(\.id))
        watch()
    }

    /// Takes tracks out of the library (the files stay where they are); `exclude` keeps later
    /// scans from adding them again.
    func forget(_ ids: [Int64], exclude: Bool = false) {
        let set = Set(ids)
        guard !set.isEmpty else { return }
        if exclude { for t in tracks where set.contains(t.id) && !t.missing { excluded.insert(t.path) } }
        for id in set {
            try? FileManager.default.removeItem(at: analysisURL(id))
            try? FileManager.default.removeItem(at: cuesURL(id))
        }
        tracks.removeAll { set.contains($0.id) }
        changed()
    }

    /// Tracks whose files have gone (moved outside the library's folders, or deleted).
    var missing: [LocalTrack] { tracks.filter(\.missing) }

    func forgetMissing() { forget(missing.map(\.id)) }

    /// Lets the files taken out of the library back in.
    func includeExcluded() {
        excluded = []
        save()
        rescan()
    }

    // MARK: Scanning

    /// Looks through the folders for new, changed and missing files.
    func rescan() {
        guard enabled else { return }
        if scanning { rescanAgain = true; return }
        scanning = true
        scanFound = 0
        scanRead = 0
        let roots = folders, skip = excluded
        scanTask = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { LocalLibrary.listFiles(roots).filter { !skip.contains($0.path) } }.value
            guard let self, !Task.isCancelled else { return }
            await self.apply(found)
            self.scanning = false
            self.lastScan = Date()
            if self.rescanAgain { self.rescanAgain = false; self.rescan() }
        }
    }

    struct FoundFile: Sendable {
        let path: String
        let size: Int64
        let modified: Date
    }

    nonisolated static func listFiles(_ roots: [String]) -> [FoundFile] {
        var out: [FoundFile] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        for root in roots {
            guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: keys,
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let u as URL in e {
                guard extensions.contains(u.pathExtension.lowercased()),
                      let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
                out.append(FoundFile(path: u.standardizedFileURL.path, size: Int64(v.fileSize ?? 0), modified: v.contentModificationDate ?? .distantPast))
            }
        }
        return out
    }

    private func apply(_ found: [FoundFile]) async {
        reindex()
        scanFound = found.count
        let seen = Set(found.map(\.path))
        // Gone: marked missing (kept, with their cues, in case they come back or turn up elsewhere).
        var changedAny = false
        for i in tracks.indices where !seen.contains(tracks[i].path) && !tracks[i].missing {
            tracks[i].missing = true
            changedAny = true
        }
        // New or changed files are read; unchanged ones are skipped.
        var todo: [FoundFile] = []
        for f in found {
            if let i = byPath[f.path] {
                let t = tracks[i]
                if t.missing { tracks[i].missing = false; changedAny = true }
                if t.size == f.size && abs(t.modified.timeIntervalSince(f.modified)) < 1 { continue }
            }
            todo.append(f)
        }
        scanRead = found.count - todo.count
        if changedAny { changed() }
        // Read a few at once; the list grows as they come in.
        var batch: [LocalTrack] = []
        await withTaskGroup(of: (FoundFile, Tags?).self) { group in
            var it = todo.makeIterator()
            for _ in 0..<6 { if let f = it.next() { group.addTask { (f, await LocalLibrary.readTags(f.path)) } } }
            while let (f, tags) = await group.next() {
                if Task.isCancelled { break }
                if let next = it.next() { group.addTask { (next, await LocalLibrary.readTags(next.path)) } }
                scanRead += 1
                if let t = await place(f, tags) { batch.append(t) }
                if batch.count >= 200 { insert(batch); batch = [] }
            }
        }
        insert(batch)
        pump()
    }

    /// A file's track, new or updated (a changed file is analysed again).
    private func place(_ f: FoundFile, _ tags: Tags?) async -> LocalTrack? {
        reindex()
        let tags = tags ?? Tags.unreadable(f.path)
        let art = await artworkID(tags)
        if let i = byPath[f.path] {
            var t = tracks[i]
            t.size = f.size
            t.modified = f.modified
            t.apply(tags, artwork: art)
            t.status = .pending
            t.error = nil
            t.version = nil
            t.vocals = nil
            t.vocal = nil
            tracks[i] = t
            try? FileManager.default.removeItem(at: analysisURL(t.id))
            changed()
            return nil
        }
        // A file that moved within the library keeps its track (and its cues): the same size,
        // length and tags as one that went missing.
        if let i = tracks.firstIndex(where: { $0.missing && $0.size == f.size && $0.title == tags.title && $0.artist == tags.artist
            && abs($0.durationMs - tags.durationMs) < 1000 }) {
            tracks[i].path = f.path
            tracks[i].missing = false
            tracks[i].modified = f.modified
            indexDirty = true
            changed()
            return nil
        }
        var t = LocalTrack(id: nextID, path: f.path, size: f.size, modified: f.modified, added: Date(), title: "", artist: "", album: "",
                           albumArtist: "", genres: [], durationMs: 0, format: "", playable: false)
        nextID -= 1
        t.apply(tags, artwork: art)
        if !t.playable { t.status = .failed; t.error = "The DJ app can't play \(t.format) files." }
        return t
    }

    private func insert(_ batch: [LocalTrack]) {
        guard !batch.isEmpty else { return }
        tracks += batch
        changed()
        pump()
    }

    // MARK: Tags and artwork

    struct Tags: Sendable {
        var title = ""
        var artist = ""
        var album = ""
        var albumArtist = ""
        var genres: [String] = []
        var year: Int?
        var durationMs: Int64 = 0
        var format = ""
        var playable = false
        var bitrateKbps: Int?
        var sampleRate: Int?
        var bitDepth: Int?
        var artwork: Data?

        static func unreadable(_ path: String) -> Tags {
            var t = Tags()
            t.title = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            t.format = URL(fileURLWithPath: path).pathExtension.uppercased()
            return t
        }
    }

    /// Reads a file's tags (ID3, MP4, Vorbis comments…), length, format and artwork.
    nonisolated static func readTags(_ path: String) async -> Tags? {
        let url = URL(fileURLWithPath: path)
        var t = Tags.unreadable(path)
        // The format, from the audio itself.
        if let f = try? AVAudioFile(forReading: url) {
            let asbd = f.fileFormat.streamDescription.pointee
            t.sampleRate = Int(asbd.mSampleRate)
            t.durationMs = Int64(Double(f.length) / max(1, f.fileFormat.sampleRate) * 1000)
            switch asbd.mFormatID {
            case kAudioFormatMPEGLayer3: t.format = "MP3"; t.playable = true
            case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2: t.format = "AAC"; t.playable = true
            case kAudioFormatAppleLossless: t.format = "ALAC"; t.playable = true
            case kAudioFormatFLAC: t.format = "FLAC"; t.playable = true
            case kAudioFormatLinearPCM:
                let ext = url.pathExtension.lowercased()
                t.format = ext.hasPrefix("aif") ? "AIFF" : ext == "caf" ? "CAF" : "WAV"
                t.playable = true
                t.bitDepth = Int(asbd.mBitsPerChannel)
            default: t.format = url.pathExtension.uppercased()
            }
            if asbd.mFormatID == kAudioFormatFLAC || asbd.mFormatID == kAudioFormatAppleLossless {
                t.bitDepth = [1: 16, 2: 20, 3: 24, 4: 32][Int(asbd.mFormatFlags)]
            }
            if t.durationMs > 0, let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize {
                t.bitrateKbps = Int(Double(size) * 8 / (Double(t.durationMs) / 1000) / 1000)
            }
        }
        // The tags.
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return t }
        var albumArtist = "", genre = "", year = ""
        for m in items {
            let id = m.identifier?.rawValue ?? ""
            let key = id.split(separator: "/").last.map(String.init)?.uppercased() ?? ""
            if m.commonKey == .commonKeyArtwork {
                if t.artwork == nil, let d = try? await m.load(.dataValue) { t.artwork = d }
                continue
            }
            guard let v = try? await m.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { continue }
            switch m.commonKey {
            case .commonKeyTitle?: t.title = v
            case .commonKeyArtist?: t.artist = v
            case .commonKeyAlbumName?: t.album = v
            case .commonKeyCreationDate?: if year.isEmpty { year = v }
            default: break
            }
            switch key {
            case "ALBUMARTIST", "ALBUM ARTIST", "TPE2", "AART", "%00AART": albumArtist = v
            case "GENRE", "TCON", "%A9GEN", "©GEN": genre = v
            case "DATE", "YEAR", "TDRC", "TYER", "TORY", "%A9DAY", "©DAY", "ORIGINALDATE": if year.isEmpty { year = v }
            default: break
            }
        }
        t.albumArtist = albumArtist
        t.genres = Self.splitGenres(genre)
        if let y = Int(year.prefix(4)), y > 1800, y < 2200 { t.year = y }
        return t
    }

    /// "House; Deep House", "(13)Pop", "House/Techno" → separate genres.
    nonisolated static func splitGenres(_ raw: String) -> [String] {
        var s = raw
        // ID3v1 numbers in brackets ("(13)") are dropped.
        while let r = s.range(of: #"\(\d+\)"#, options: .regularExpression) { s.removeSubrange(r) }
        let parts = s.split(whereSeparator: { ";/,|\u{0}".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }
        var out: [String] = []
        for p in parts where !p.isEmpty && Int(p) == nil && !out.contains(where: { $0.caseInsensitiveCompare(p) == .orderedSame }) { out.append(p) }
        return out
    }

    /// The album's artwork id, saving its picture the first time.
    private func artworkID(_ tags: Tags) async -> Int64? {
        guard let data = tags.artwork else { return nil }
        let key = (tags.albumArtist.isEmpty ? tags.artist : tags.albumArtist).lowercased() + "\u{1f}" + (tags.album.isEmpty ? tags.title : tags.album).lowercased()
        if let id = artworkIDs[key] { return id }
        let id = -Int64(artworkIDs.count + 1)
        artworkIDs[key] = id
        let url = artworkURL(id)
        await Task.detached(priority: .utility) {
            guard let img = NSImage(data: data), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            let side = 600
            let scale = min(1, Double(side) / Double(max(cg.width, cg.height)))
            let w = max(1, Int(Double(cg.width) * scale)), h = max(1, Int(Double(cg.height) * scale))
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let out = ctx.makeImage() else { return }
            let rep = NSBitmapImageRep(cgImage: out)
            try? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])?.write(to: url, options: .atomic)
        }.value
        return id
    }

    func artworkURL(_ id: Int64) -> URL { dir.appending(path: "artwork/\(-id).jpg") }

    // MARK: Watching the folders

    private func watch() {
        watcher = nil
        guard enabled, !folders.isEmpty else { return }
        watcher = FolderWatcher(paths: folders) { [weak self] in
            Task { @MainActor in self?.rescan() }
        }
    }

    // MARK: Analysis

    private func analysisURL(_ id: Int64) -> URL { dir.appending(path: "analysis/\(-id).json") }
    private func cuesURL(_ id: Int64) -> URL { dir.appending(path: "cues/\(-id).json") }

    private func needsAnalysis(_ t: LocalTrack) -> Bool {
        t.canPlay && (t.status == .pending || (t.status == .ready && t.version != DJAnalyzer.version))
    }

    /// Tracks still to analyse.
    var pendingCount: Int { tracks.reduce(0) { $0 + (needsAnalysis($1) ? 1 : 0) } }
    var analysedCount: Int { tracks.reduce(0) { $0 + ($1.status == .ready && $1.version == DJAnalyzer.version ? 1 : 0) } }
    var failedCount: Int { tracks.reduce(0) { $0 + ($1.status == .failed ? 1 : 0) } }

    var isPaused: Bool { paused }

    func pause() { paused = true; revision += 1 }
    func resume() { paused = false; revision += 1; pump() }

    /// Analyses these tracks next (a deck or a set needs them).
    func prioritize(_ ids: [Int64]) {
        let want = ids.filter { id in track(id).map(needsAnalysis) ?? false }
        guard !want.isEmpty else { return }
        priority.removeAll { want.contains($0) }
        priority.insert(contentsOf: want, at: 0)
        pump(force: true)
    }

    /// Analyses tracks again (after the person asks, or a failed one).
    func reanalyse(_ ids: [Int64]) {
        for id in ids {
            update(id) { $0.status = .pending; $0.error = nil; $0.version = nil; $0.vocals = nil; $0.vocal = nil }
        }
        changed()
        prioritize(ids)
    }

    /// Starts analyses until `workers` are running: prioritised tracks first, then (with
    /// Analyse all on, and not paused) the rest, newest first.
    private func pump(force: Bool = false) {
        guard enabled else { return }
        while analysing.count < workers {
            var next: LocalTrack?
            while next == nil, !priority.isEmpty {
                let id = priority.removeFirst()
                if let t = track(id), needsAnalysis(t), !analysing.contains(id) { next = t }
            }
            if next == nil, analyseAll, !paused || force {
                next = tracks.last { needsAnalysis($0) && !analysing.contains($0.id) }
            }
            guard let t = next else { return }
            analyse(t)
        }
    }

    private func analyse(_ t: LocalTrack) {
        analysing.insert(t.id)
        let url = t.url, id = t.id, out = analysisURL(t.id)
        Task { [weak self] in
            let result: Result<AnalysisResult, Error> = await Task.detached(priority: .utility) {
                do {
                    let r = try DJAnalyzer.analyze(url: url)
                    if let data = try? JSONEncoder().encode(r) { try? data.write(to: out, options: .atomic) }
                    return .success(r)
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            self.analysing.remove(id)
            switch result {
            case let .success(r):
                self.update(id) { t in
                    t.status = .ready
                    t.error = nil
                    t.version = DJAnalyzer.version
                    t.bpm = r.bpm
                    t.key = r.key
                    t.camelot = r.camelot
                    t.bpmConfidence = r.bpmConfidence
                    t.keyConfidence = r.keyConfidence
                    t.rawEnergy = r.energy
                    t.gainDb = r.gainDb
                    t.sound = r.sound
                    if t.durationMs == 0 { t.durationMs = Int64(r.duration * 1000) }
                }
                self.details[id] = nil
            case let .failure(e):
                self.update(id) { t in
                    t.status = .failed
                    t.version = DJAnalyzer.version
                    t.error = (e as? LocalizedError)?.errorDescription ?? e.localizedDescription
                }
            }
            self.changed()
            self.pump()
        }
    }

    // MARK: Levels and sound

    private func refreshLevels() {
        guard levelsDirty else { return }
        levelsDirty = false
        sortedEnergies = tracks.compactMap { $0.status == .ready ? $0.rawEnergy : nil }.sorted()
        let vecs = tracks.compactMap { $0.status == .ready ? $0.sound : nil }.filter { $0.count == 31 }
        guard vecs.count >= 2 else { soundMean = []; soundScale = []; return }
        let n = Float(vecs.count)
        var mean = [Float](repeating: 0, count: 31)
        for v in vecs { for i in 0..<31 { mean[i] += v[i] / n } }
        var sd = [Float](repeating: 0, count: 31)
        for v in vecs { for i in 0..<31 { sd[i] += (v[i] - mean[i]) * (v[i] - mean[i]) / n } }
        soundMean = mean
        soundScale = sd.map { 1 / max(1e-6, $0.squareRoot()) }
    }

    /// A raw energy's level among the library's tracks (0 calmest … 1 most intense).
    func level(_ raw: Double) -> Double {
        refreshLevels()
        let es = sortedEnergies
        guard es.count >= 2 else { return min(1, max(0, raw)) }
        var lo = 0, hi = es.count
        while lo < hi { let m = (lo + hi) / 2; if es[m] < raw { lo = m + 1 } else { hi = m } }
        return Double(lo) / Double(es.count - 1)
    }

    /// The raw energy at a level (the first track at or above it, or the last at or below).
    func rawEnergy(atLevel level: Double, atLeast: Bool) -> Double {
        refreshLevels()
        let es = sortedEnergies
        guard es.count >= 2 else { return level }
        let f = max(0, min(1, level)) * Double(es.count - 1)
        return es[Int(atLeast ? (f - 1e-9).rounded(.up) : (f + 1e-9).rounded(.down))]
    }

    /// How alike two tracks sound (cosine of their standardised sound, −1…1), nil if unknown.
    func similarity(_ a: Int64, _ b: Int64) -> Double? {
        refreshLevels()
        guard let va = track(a)?.sound, let vb = track(b)?.sound else { return nil }
        return similarity(va, vb)
    }

    func similarity(_ va: [Float], _ vb: [Float]) -> Double? {
        refreshLevels()
        guard va.count == 31, vb.count == 31, soundScale.count == 31 else { return nil }
        var d = 0.0, na = 0.0, nb = 0.0
        for i in 0..<31 {
            let x = Double((va[i] - soundMean[i]) * soundScale[i]), y = Double((vb[i] - soundMean[i]) * soundScale[i])
            d += x * y; na += x * x; nb += y * y
        }
        return na > 0 && nb > 0 ? d / (na * nb).squareRoot() : nil
    }

    // MARK: As the app's tracks

    func djTrack(_ t: LocalTrack) -> DJTrack {
        let ready = t.status == .ready && t.version == DJAnalyzer.version
        let analysis: DJTrack.AnalysisPayload = ready ? .ready : (t.status == .failed ? .failed : .pending)
        return DJTrack(id: t.id, title: t.title, artist: t.artist, album: t.album, durationMs: t.durationMs, year: t.year,
                       genres: t.genres.isEmpty ? nil : t.genres, artworkId: t.artwork, playable: t.canPlay, format: t.format,
                       bitrateKbps: t.bitrateKbps, sampleRate: t.sampleRate, bitDepth: t.bitDepth, trackGainDb: t.gainDb,
                       analysis: analysis, bpm: t.bpm, key: t.key, camelot: t.camelot, energy: t.rawEnergy.map(level), estimated: nil,
                       audioUrl: t.url.absoluteString)
    }

    @ObservationIgnored private var details: [Int64: AnalysisResult] = [:]

    func analysisResult(_ id: Int64) -> AnalysisResult? {
        if let r = details[id] { return r }
        guard let data = try? Data(contentsOf: analysisURL(id)), let r = try? JSONDecoder().decode(AnalysisResult.self, from: data) else { return nil }
        if details.count > 64 { details.removeAll() }
        details[id] = r
        return r
    }

    /// The track with its whole analysis and the person's cues, as the server gives it.
    func detail(_ id: Int64) throws -> DJDetail {
        guard let t = track(id) else { throw DJError("That track isn't in the library any more.") }
        let base = djTrack(t)
        var v = DJDetail.Value2Payload(cues: cues(id))
        if base.analysis == .ready, let r = analysisResult(id) {
            v.bpmConfidence = r.bpmConfidence
            v.keyConfidence = r.keyConfidence
            v.beatGrid = .init(firstBeatMs: r.grid.firstBeat * 1000, firstDownbeatMs: r.grid.firstDownbeat * 1000, beatsPerBar: r.grid.beatsPerBar,
                               segments: r.grid.segments.map { .init(startMs: Int64(($0.start * 1000).rounded()), bpm: $0.bpm) })
            v.energyCurve = r.energyCurve.map { level(Double($0)) }
            v.sections = r.sections.compactMap { s in
                guard let k = Components.Schemas.DjSection.KindPayload(rawValue: s.kind.rawValue) else { return nil }
                return .init(startMs: Int64((s.start * 1000).rounded()), endMs: Int64((s.end * 1000).rounded()), kind: k, bars: s.bars)
            }
            v.cuePoints = r.cuePoints.compactMap { k, t in
                Components.Schemas.DjCuePoint.KindPayload(rawValue: k).map { .init(ms: Int64((t * 1000).rounded()), kind: $0) }
            } + r.drops.dropFirst().map { .init(ms: Int64(($0 * 1000).rounded()), kind: .drop) }
            v.cuePoints?.sort { $0.ms < $1.ms }
            v.vocals = t.vocals?.map { .init(startMs: Int64(($0.start * 1000).rounded()), endMs: Int64(($0.end * 1000).rounded())) }
        }
        return DJDetail(value1: base, value2: v)
    }

    // MARK: Cues, grid edits and plays

    func cues(_ id: Int64) -> DJCues? {
        guard let data = try? Data(contentsOf: cuesURL(id)) else { return nil }
        return try? JSONDecoder().decode(DJCues.self, from: data)
    }

    @discardableResult
    func saveCues(_ id: Int64, _ c: DJCues) throws -> DJCues {
        guard track(id) != nil else { throw DJError("That track isn't in the library any more.") }
        let data = try JSONEncoder().encode(c)
        try data.write(to: cuesURL(id), options: .atomic)
        return c
    }

    func played(_ id: Int64) {
        update(id) { $0.plays += 1; $0.lastPlayed = Date() }
        save()
    }

    /// Where a track is sung, heard in its stems: kept, so mashups and "fewer vocals" or "more
    /// vocals" know it next time without making its stems again.
    func setVocals(_ id: Int64, spans: [Span]) {
        guard let t = track(id), t.vocals != spans, t.durationMs > 0 else { return }
        let sung = spans.reduce(0) { $0 + max(0, $1.end - $1.start) }
        update(id) { $0.vocals = spans; $0.vocal = min(1, sung / (Double(t.durationMs) / 1000)) }
        save()
    }

    // MARK: Lists

    /// Tracks matching a query, as the server's /dj/tracks answers it.
    func list(_ q: TrackQuery) -> (items: [DJTrack], total: Int) {
        reindex()
        var pool: [LocalTrack]
        if let ids = q.ids, !ids.isEmpty {
            pool = ids.split(separator: ",").compactMap { Int64($0).flatMap { byID[$0] }.map { tracks[$0] } }
        } else {
            pool = tracks
        }
        let text = q.q?.trimmingCharacters(in: .whitespaces) ?? ""
        let keys = Set((q.camelot ?? "").split(separator: ",").map { $0.uppercased() })
        let eMin = (q.energyMin ?? 0) > 0 ? rawEnergy(atLevel: q.energyMin!, atLeast: true) : nil
        let eMax = (q.energyMax ?? 1) < 1 && (q.energyMax ?? 0) > 0 ? rawEnergy(atLevel: q.energyMax!, atLeast: false) : nil
        let genre = q.genre?.trimmingCharacters(in: .whitespaces) ?? ""
        pool = pool.filter { t in
            if !text.isEmpty && ![t.title, t.artist, t.album].contains(where: { $0.localizedCaseInsensitiveContains(text) }) { return false }
            if let v = q.bpmMin, v > 0, (t.bpm ?? 0) < v { return false }
            if let v = q.bpmMax, v > 0, (t.bpm ?? .infinity) > v { return false }
            if !keys.isEmpty && !keys.contains(t.camelot ?? "") { return false }
            if let e = eMin, (t.rawEnergy ?? -1) < e { return false }
            if let e = eMax, (t.rawEnergy ?? 2) > e { return false }
            if !genre.isEmpty && !t.genres.contains(where: { $0.caseInsensitiveCompare(genre) == .orderedSame }) { return false }
            if let a = q.analysed, a != (t.status == .ready && t.version == DJAnalyzer.version) { return false }
            if let p = q.playable, p != t.canPlay { return false }
            return true
        }
        if q.ids == nil || q.sort != nil {
            let desc = q.desc ?? false
            func cmp<T: Comparable>(_ a: T?, _ b: T?) -> Bool? {
                switch (a, b) {
                case let (x?, y?): x == y ? nil : (desc ? x > y : x < y)
                case (_?, nil): true // unknown values last either way
                case (nil, _?): false
                default: nil
                }
            }
            func camelotOrder(_ c: String?) -> Int? {
                guard let c, let n = Int(c.dropLast()) else { return nil }
                return n * 2 + (c.hasSuffix("B") ? 1 : 0)
            }
            pool.sort { a, b in
                let r: Bool?
                switch q.sort ?? .title {
                case .title: r = cmp(a.title.lowercased(), b.title.lowercased())
                case .artist: r = cmp(a.artist.lowercased(), b.artist.lowercased())
                case .album: r = cmp(a.album.lowercased(), b.album.lowercased())
                case .bpm: r = cmp(a.bpm, b.bpm)
                case .key: r = cmp(camelotOrder(a.camelot), camelotOrder(b.camelot))
                case .energy: r = cmp(a.rawEnergy, b.rawEnergy)
                case .duration: r = cmp(a.durationMs, b.durationMs)
                case .added: r = cmp(a.added, b.added) ?? cmp(-a.id, -b.id)
                }
                return r ?? (a.id > b.id)
            }
        }
        let total = pool.count
        let from = min(total, max(0, q.offset ?? 0))
        let to = q.limit.map { min(total, from + max(0, $0)) } ?? total
        return (pool[from..<to].map(djTrack), total)
    }

    /// The library's genres (most tracks first, up to 300) and the families they make up.
    func genres() -> DJGenres {
        var per: [String: Int] = [:], display: [String: String] = [:]
        var fam: [String: Set<Int64>] = [:]
        for t in tracks {
            for g in t.genres {
                let k = g.lowercased()
                per[k, default: 0] += 1
                if display[k] == nil { display[k] = g }
                for f in GenreFamilies.families(of: k) { fam[f, default: []].insert(t.id) }
            }
        }
        var gs = per.map { k, n in
            Components.Schemas.DjGenre(name: display[k]!, tracks: n, families: GenreFamilies.families(of: k).compactMap(GenreFamily.init(rawValue:)))
        }
        gs.sort { $0.tracks != $1.tracks ? $0.tracks > $1.tracks : $0.name < $1.name }
        let fs = GenreFamilies.all.compactMap { f -> Components.Schemas.DjGenreFamily? in
            guard let n = fam[f.id]?.count, n > 0, let id = GenreFamily(rawValue: f.id) else { return nil }
            return .init(id: id, tracks: n)
        }.sorted { $0.tracks > $1.tracks }
        return DJGenres(families: fs, genres: Array(gs.prefix(300)))
    }
}

/// Calls back (after a few seconds' quiet) when anything changes under some folders.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: () -> Void

    init(paths: [String], onChange: @escaping () -> Void) {
        self.onChange = onChange
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().onChange()
        }
        stream = FSEventStreamCreate(nil, callback, &ctx, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 5,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}

private extension LocalTrack {
    mutating func apply(_ tags: LocalLibrary.Tags, artwork: Int64?) {
        title = tags.title
        artist = tags.artist.isEmpty ? tags.albumArtist : tags.artist
        album = tags.album
        albumArtist = tags.albumArtist
        genres = tags.genres
        year = tags.year
        durationMs = tags.durationMs
        format = tags.format
        playable = tags.playable
        bitrateKbps = tags.bitrateKbps
        sampleRate = tags.sampleRate
        bitDepth = tags.bitDepth
        self.artwork = artwork ?? self.artwork
    }
}
