import AVFoundation
import Foundation
import MarqueeAPI
import MediaPlayer
import Observation
import os
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// App-wide music playback with a queue (MUSIC-13). AVQueuePlayer holds the current track
/// and the one that follows, so tracks change without a gap; each track has its own
/// playback session on the server (the next one is a "preload" session until it plays).
@MainActor @Observable
public final class MusicPlayer {
    /// What's playing: an album, a playlist or a station. Stations with a radio request
    /// top themselves up as they play (MUSIC-3); `context` is the station's (Station.context).
    public struct Source: Sendable {
        public let title: String
        public let radio: RadioRequest?
        public let context: String?
        /// A generated station that has neither a radio request nor a context of its own.
        private let generated: Bool
        public init(title: String, radio: RadioRequest? = nil, context: String? = nil, generated: Bool = false) {
            self.title = title
            self.radio = radio
            self.context = context
            self.generated = generated
        }
        /// A radio or generated station, as opposed to an album or the listener's own playlist.
        public var isStation: Bool { generated || radio != nil || context != nil }
    }

    /// Volume levelling (MUSIC-9): auto uses album gain while an album plays in order.
    public enum Levelling: String, CaseIterable, Sendable {
        case auto, track, album, off
        public var label: String {
            switch self {
            case .auto: t("Automatic")
            case .track: t("Track")
            case .album: t("Album")
            case .off: t("Off")
            }
        }
    }

    /// DJ modes (MUSIC-6): a DJ weaves a track in every few songs.
    public enum DJ: String, CaseIterable, Sendable {
        case wander, superfan, deepCuts = "deep_cuts", sameEra = "same_era"
        public var label: String {
            switch self {
            case .wander: t("Wander")
            case .superfan: t("Superfan")
            case .deepCuts: t("Deep Cuts")
            case .sameEra: t("Same Era")
            }
        }
        public var help: String {
            switch self {
            case .wander: t("Similar sound, other artists")
            case .superfan: t("More from the same artists")
            case .deepCuts: t("The artist's tracks you play least")
            case .sameEra: t("Similar sound from the same years")
            }
        }
    }

    public enum Sleep: Equatable, Sendable {
        case at(Date)
        case endOfTrack
    }

    public private(set) var queue = PlayQueue() {
        didSet {
            // Kept apart from the queue, so what shows only the track playing (the Apple TV's
            // sidebar, the bars along the bottom) redraws when it changes, not at every top-up.
            let c = queue.current
            if c != current || c?.dj != current?.dj { current = c }
            scheduleSave()
        }
    }
    public private(set) var source: Source?
    /// Sleep timer: pause at a time or when the current track ends.
    public var sleep: Sleep? { didSet { scheduleSleep() } }
    /// Show the audio quality in Now Playing and track lists (MUSIC-23); per device, off by
    /// default.
    public var showAudioQuality = UserDefaults.standard.bool(forKey: "marquee.showAudioQuality") {
        didSet { UserDefaults.standard.set(showAudioQuality, forKey: "marquee.showAudioQuality") }
    }
    /// What the server streams for each queue entry when it isn't the original file.
    public private(set) var streamed: [Int: StreamedAudio] = [:]
    /// The current track's stream when it isn't the original (a transcode for the remote
    /// quality limit, say).
    public var currentStreamed: StreamedAudio? { current.flatMap { streamed[$0.id] } }
    public var dj: DJ? = DJ(rawValue: UserDefaults.standard.string(forKey: "marquee.dj") ?? "") {
        didSet {
            UserDefaults.standard.set(dj?.rawValue, forKey: "marquee.dj")
            djCount = 0
        }
    }
    @ObservationIgnored private var djCount = 0
    @ObservationIgnored private var djBusy = false
    /// Volume levelling is always on (Automatic): album gain while an album plays in order,
    /// else track gain. It's no longer a setting.
    public let levelling: Levelling = .auto
    /// Crossfade length in seconds, 0 = off (MUSIC-9). Albums played in order stay gapless.
    public var crossfade: Int = UserDefaults.standard.integer(forKey: "marquee.crossfade") {
        didSet { UserDefaults.standard.set(crossfade, forKey: "marquee.crossfade") }
    }
    /// The equaliser (iOS/iPadOS): biquads in an audio tap on each track's mix.
    public let equalizer = Equalizer()
    /// Playing to an AirPlay device, where the equaliser may not be heard.
    public private(set) var airPlaying = false
    /// A level for all the music in this app, 0–1 (the Mac's own volume control; 1 elsewhere). The
    /// levelling and crossfade work beneath it.
    public var appVolume: Float = 1 {
        didSet { if fadeTask == nil, fader == nil { player.volume = appVolume } }
    }
    /// Someone else (a video) owns the system's Now Playing for now: the music leaves it alone.
    @ObservationIgnored public var nowPlayingBorrowed = false {
        didSet { if !nowPlayingBorrowed, nowPlayingBorrowed != oldValue { updateNowPlaying() } }
    }
    /// Lets media keys go to something else first (a video): true means it was handled.
    @ObservationIgnored public var mediaCommandOverride: ((MediaCommand) -> Bool)?
    #if os(macOS)
    /// The Core Audio device this app's music plays on; nil is the system default. Set on the
    /// player, so the levelling and equaliser tap (on each item's audio mix, ahead of the output)
    /// go with it, and other apps stay where they are.
    public var audioOutputDeviceUID: String? {
        get { player.audioOutputDeviceUniqueID }
        set {
            player.audioOutputDeviceUniqueID = newValue
            fader?.audioOutputDeviceUniqueID = newValue
        }
    }

    /// For AVRoutePickerView: AirPlay chosen there carries this player.
    public var routingPlayer: AVPlayer { player }
    #endif
    @ObservationIgnored private var fader: AVPlayer?
    @ObservationIgnored private var fadeTask: Task<Void, Never>?
    @ObservationIgnored private var fadingFrom: ObjectIdentifier?
    @ObservationIgnored private var fadedSession: (Loaded, Double)?
    /// Where tracks mix, from the server (smart crossfades), per track and crossfade length.
    @ObservationIgnored private var mixPoints = CrossfadePointsCache()
    public private(set) var playing = false
    /// Playing, but waiting for the stream (the play button shows it's loading).
    public private(set) var waiting = false
    public private(set) var time: Double = 0
    public private(set) var duration: Double = 0
    public private(set) var current: PlayQueue.Entry?
    /// A short message when a track couldn't play (shown in Now Playing for a few seconds).
    public private(set) var error: String?
    @ObservationIgnored private var errorTask: Task<Void, Never>?

    private let app: AppSession
    /// Downloaded tracks play from the device, with or without the server (MUSIC-14).
    @ObservationIgnored public var downloads: Downloads?
    @ObservationIgnored private let player = AVQueuePlayer()
    /// Server session (and loudness) per player item.
    private struct Loaded {
        let entry: Int
        let session: String
        let trackGain: Double?
        let albumGain: Double?
        let peak: Double?
        /// HLS streams can't take an audio tap (no equaliser).
        var hls = false
        /// The levelling gain in effect (linear; above 1 through the tap) and the audio track
        /// it's set on, so the crossfade tail plays at the same level.
        var gain = 1.0
        var trackID: CMPersistentTrackID?
        /// Asked for at the lighter bitrate (a slow connection), and whether that converted it.
        var capped = false
        var light = false
    }
    @ObservationIgnored private var sessions: [ObjectIdentifier: Loaded] = [:]
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var refilling = false
    /// Bumped by every top-up, so a slower one that was overtaken (by an early top-up) is dropped.
    @ObservationIgnored private var refillGeneration = 0
    /// Bumped whenever something else starts playing, so a station's late top-up is dropped.
    @ObservationIgnored private var sourceGeneration = 0
    /// The radio's queue ran out (top-ups failed, or came back empty): it carries on as soon as
    /// one brings something.
    @ObservationIgnored private var radioRanOut = false
    @ObservationIgnored private var radioRetry: Task<Void, Never>?
    /// Skips and plays-through of the radio playing, which steer its top-ups (MUSIC-17).
    @ObservationIgnored private var steering = RadioSteering()
    /// The entry last counted as played through (the 80% mark passes on every tick after it).
    @ObservationIgnored private var playedThrough: Int?
    @ObservationIgnored private var observers: [NSKeyValueObservation] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var lastReport = Date.distantPast
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    /// The Now Playing artwork, kept by the item it belongs to (and the item being fetched).
    @ObservationIgnored private var artworkItem: Int64?
    @ObservationIgnored private var artworkLoading: Int64?
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    /// A failed preload is retried after a growing pause (while the current track plays).
    @ObservationIgnored private var preloadFailures = 0
    @ObservationIgnored private var preloadRetryAt = Date.distantPast
    /// Tracks in a row that wouldn't start, so a queue of unplayable tracks stops rather than spins.
    @ObservationIgnored private var startFailures = 0
    /// Playing when an interruption (a call, Siri, an alarm) began.
    @ObservationIgnored private var interruptedWhilePlaying = false
    /// Paused on purpose (not by an interruption or the end of the queue).
    @ObservationIgnored private var userPaused = false
    /// When an interruption began (nil once it ended), and when the headphones or speaker the
    /// music played on went away: the system pauses the player for both, rightly.
    @ObservationIgnored private var interruptedAt: Date?
    @ObservationIgnored private var routeLostAt = Date.distantPast
    /// Checks a pause nobody asked for (see `pausedByItself`).
    @ObservationIgnored private var pauseCheck: Task<Void, Never>?
    @ObservationIgnored private var waitingTask: Task<Void, Never>?
    /// What's been reported to the server's log per item, so each problem is told once.
    @ObservationIgnored private var reported: [ObjectIdentifier: Set<String>] = [:]
    #if os(iOS)
    /// Time asked of iOS to recover a track that stopped while the app is in the background:
    /// with no sound playing, the app is suspended within seconds and the reload never happens.
    @ObservationIgnored private var recoveryTask: UIBackgroundTaskIdentifier = .invalid
    #endif
    /// The remote device played the queue to its end: nothing to carry on with here.
    @ObservationIgnored private var remoteQueueEnded = false
    /// The entry whose preload session is being created (avoids preloading it twice).
    @ObservationIgnored private var preloading: Int?
    /// Bumped by every rebuild, so a slow session start for an older track is dropped.
    @ObservationIgnored private var buildGeneration = 0
    /// Item status observations, so a track that fails to load is noticed.
    @ObservationIgnored private var itemObservers: [ObjectIdentifier: NSKeyValueObservation] = [:]
    /// Sessions being ended on the server (their last report and stop), until they have been.
    @ObservationIgnored private var ending: [UUID: Task<Void, Never>] = [:]
    /// The entry already retried after a failure (one retry, then on to the next track).
    @ObservationIgnored private var retriedEntry: Int?
    /// The current item whose failure is being handled: a failure is often reported more than
    /// once (the item's status, the end-of-track notification, the stall watch), and a second
    /// report used to skip the track while the first was still trying it again.
    @ObservationIgnored private var failingItem: ObjectIdentifier?
    /// Waits for the server to answer again after a stream was lost with it (the phone between
    /// networks, say), then carries on where the track stopped.
    @ObservationIgnored private var connectionWait: Task<Void, Never>?
    /// The current track stopped where its stream was lost (not a queue put back from the
    /// device): Play waits for the server rather than skip it.
    @ObservationIgnored private var resumeAfterLoss = false
    /// The song playing and the next one, held in memory so a dropout doesn't stop the music.
    @ObservationIgnored private let buffer = SongBuffer()
    /// The connection has been too slow for the songs' own quality: music is asked for at
    /// `lightKbps` until it's fast again, the network changes, or five minutes pass.
    @ObservationIgnored private var slowConnection = false
    @ObservationIgnored private var slowSince: Date?
    /// Watches a stall of the current item (waiting for data that may never come: a stream
    /// whose session the server ended).
    @ObservationIgnored private var stallTask: Task<Void, Never>?
    @ObservationIgnored private var stallItem: ObjectIdentifier?
    /// UI tests: the first preloaded track's server session is ended at once, as when the
    /// server dropped it, so the player has to load it again.
    @ObservationIgnored private var killNextPreload = ProcessInfo.processInfo.arguments.contains("-marquee-test-dead-preload")
    /// A queue put back from the device (`restoreSavedQueue`): where the current track carries
    /// on from when play is pressed (nothing is loaded until then).
    @ObservationIgnored private var resumeAt: Double?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var lastPositionSave = Date.distantPast

    public init(app: AppSession) {
        self.app = app
        player.actionAtItemEnd = .advance
        observers.append(player.observe(\.currentItem, options: [.old, .new]) { [weak self] _, change in
            let old = change.oldValue.flatMap { $0 }.map(ObjectIdentifier.init)
            Task { @MainActor in self?.currentItemChanged(previous: old) }
        })
        observers.append(player.observe(\.timeControlStatus) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor in self?.statusChanged(status) }
        })
        installTimeObserver()
        NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            guard let item = n.object as? AVPlayerItem else { return }
            let id = ObjectIdentifier(item)
            MainActor.assumeIsolated {
                self?.reportProblem(item, "stopped before the end")
                self?.itemFailed(id)
            }
        }
        // A stream whose session the server ended answers 404 (or 410): load it again rather
        // than wait on it.
        NotificationCenter.default.addObserver(forName: AVPlayerItem.newErrorLogEntryNotification, object: nil, queue: .main) { [weak self] n in
            guard let item = n.object as? AVPlayerItem, let code = item.errorLog()?.events.last?.errorStatusCode else { return }
            let id = ObjectIdentifier(item)
            MainActor.assumeIsolated {
                guard code == 404 || code == 410 else {
                    self?.reportProblem(item, "stream error \(code)") // told, not acted on: the player may well carry on
                    return
                }
                self?.itemFailed(id)
            }
        }
        setUpRemoteCommands()
        buffer.onComplete = { [weak self] entry in self?.songBuffered(entry) }
        buffer.onSpeed = { [weak self] entry, kbps, songKbps in self?.speedMeasured(entry, kbps: kbps, songKbps: songKbps) }
        NotificationCenter.default.addObserver(forName: AppSession.networkChanged, object: app, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.networkChanged() }
        }
        #if os(iOS) || os(tvOS)
        // Going to the background: where the music is goes on the device, in case the system
        // ends the app before it's opened again.
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.saveTask?.cancel()
                self.saveQueueNow()
                self.savePosition()
            }
        }
        #endif
        equalizer.onChange = { [weak self] in
            guard let self else { return }
            for item in self.player.items() { Task { await self.applyLevel(item) } }
        }
        #if os(iOS)
        NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
            let reason = (n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            MainActor.assumeIsolated {
                if reason == .oldDeviceUnavailable { self?.routeLostAt = Date() }
                self?.updateRoute()
            }
        }
        updateRoute()
        #endif
        #if os(iOS) || os(tvOS)
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let options = AVAudioSession.InterruptionOptions(rawValue: (n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0)
            MainActor.assumeIsolated { self?.interrupted(type, shouldResume: options.contains(.shouldResume)) }
        }
        NotificationCenter.default.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.mediaServicesReset() }
        }
        #endif
        #if os(macOS)
        // AirPlay on the Mac is per player: there's no audio session to ask.
        observers.append(player.observe(\.isExternalPlaybackActive) { [weak self] p, _ in
            let on = p.isExternalPlaybackActive
            Task { @MainActor in self?.airPlaying = on }
        })
        #endif
        // Signing out, switching profile or forgetting the server ends the music.
        app.onUserChange = { [weak self] in self?.stop() }
        app.userPlaybackEnded = { [weak self] in await self?.sessionsEnded() }
    }

    /// The position, from the player twice a second. Installed again whenever the track
    /// changes, so the clock never stays stuck on an observer that stopped firing.
    private func installTimeObserver() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self, self.remote == nil else { return }
                self.time = t.seconds.isFinite ? max(0, t.seconds) : 0
                if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 { self.duration = d }
                if Date().timeIntervalSince(self.lastReport) > 15, self.playing { self.report("playing") }
                if Date().timeIntervalSince(self.lastPositionSave) > 10, self.playing { self.savePosition() }
                self.notePlayedThrough()
                // Full volume whenever no crossfade is running (one never leaves it silent).
                if self.fadeTask == nil, self.fader == nil, self.player.volume != self.appVolume { self.player.volume = self.appVolume }
                self.maybeCrossfade()
                self.retryPreloadIfDue()
            }
        }
    }

    /// Playing, paused or waiting for data. `playing` is what the person asked for (waiting
    /// counts as playing); Now Playing's clock only runs while audio actually plays.
    private func statusChanged(_ status: AVPlayer.TimeControlStatus, checked: Bool = false) {
        guard remote == nil, connectionWait == nil else { return }
        // Shown after a second: every track waits a moment as it starts.
        if status == .waitingToPlayAtSpecifiedRate, player.reasonForWaitingToPlay == .toMinimizeStalls {
            if waitingTask == nil, !waiting {
                waitingTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    guard let self, !Task.isCancelled else { return }
                    self.waitingTask = nil
                    self.waiting = self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                }
            }
        } else {
            waitingTask?.cancel()
            waitingTask = nil
            waiting = false
        }
        if status == .playing {
            pauseCheck?.cancel()
            pauseCheck = nil
            endRecovery()
        }
        // Paused, but not by the listener: checked before it counts as paused (see below).
        if status == .paused, playing, !checked, pausedByItself() { return }
        let isPlaying = status != .paused
        if playing != isPlaying {
            playing = isPlaying
            report(isPlaying ? "playing" : "paused")
        }
        if status == .playing, player.currentItem != nil {
            let t = player.currentTime().seconds
            if t.isFinite { time = max(0, t) }
        }
        watchStall(status)
        updateNowPlaying()
    }

    /// The current track waits for data: after a few seconds, check its address; a stream
    /// that's gone (404/410) is loaded again at once, and one stuck for half a minute too.
    private func watchStall(_ status: AVPlayer.TimeControlStatus) {
        guard status == .waitingToPlayAtSpecifiedRate, player.reasonForWaitingToPlay != .noItemToPlay, let item = player.currentItem else {
            stallTask?.cancel()
            stallTask = nil
            stallItem = nil
            return
        }
        let id = ObjectIdentifier(item)
        guard stallTask == nil || stallItem != id else { return }
        stallTask?.cancel()
        stallItem = id
        let url = (item.asset as? AVURLAsset)?.url
        stallTask = Task { [weak self] in
            // The song is all in memory: it carries on from there without waiting long.
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled, self.stalled(id) else { return }
            if let e = self.sessions[id]?.entry, self.buffer.isComplete(e), let url, !SongBuffer.isMemory(url) {
                self.stallTask = nil
                self.stallItem = nil
                self.itemFailed(id)
                return
            }
            // Too slow for this song's quality: the lighter one, from here.
            if self.slowConnection, self.canLighten(item) {
                self.stallTask = nil
                self.stallItem = nil
                self.lighten(item)
                return
            }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, self.stalled(id) else { return }
            self.beginRecovery()
            self.reportProblem(item, "waiting for data")
            var gone = false
            if let url, !url.isFileURL, !SongBuffer.isMemory(url) { gone = await Self.streamGone(url) }
            guard !Task.isCancelled, self.stalled(id) else { return }
            if !gone {
                try? await Task.sleep(for: .seconds(22))
                guard !Task.isCancelled, self.stalled(id) else { return }
            }
            self.stallTask = nil
            self.stallItem = nil
            self.itemFailed(id)
        }
    }

    private func stalled(_ id: ObjectIdentifier) -> Bool {
        remote == nil && player.timeControlStatus == .waitingToPlayAtSpecifiedRate && player.currentItem.map(ObjectIdentifier.init) == id
    }

    /// Whether a stream's address answers 404 or 410 (its session is gone). Only the response
    /// headers are read.
    nonisolated private static func streamGone(_ url: URL) async -> Bool {
        var r = URLRequest(url: url, timeoutInterval: 6)
        r.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: r) else { return false }
        bytes.task.cancel()
        guard let h = response as? HTTPURLResponse else { return false }
        return h.statusCode == 404 || h.statusCode == 410
    }

    // MARK: - Queue actions

    /// Plays items; `source` names what they are (an album or playlist) for Now Playing.
    /// `at` starts the first track part-way (a queue handed over from another device).
    /// `context` is set for a station's tracks played as a list (Station.context).
    public func play(_ items: [Item], start: Int = 0, shuffle: Bool = false, source: String? = nil, context: String? = nil, at seconds: Double = 0) {
        newSource(source.map { Source(title: $0, context: context) })
        queue.load(items, start: start, shuffle: shuffle, from: context.map { .init(context: $0) })
        retriedEntry = nil
        startFailures = 0
        rebuild(at: max(0, seconds))
    }

    /// Plays a generated station; with a radio request it keeps topping itself up.
    public func playStation(_ station: Station, radio: RadioRequest? = nil) {
        guard !station.items.isEmpty else { return }
        newSource(Source(title: station.title, radio: radio, context: station.context, generated: true))
        // Each play of its tracks is reported with the station's context (MUSIC-17).
        queue.load(station.items, start: 0, shuffle: false, from: .init(context: station.context))
        retriedEntry = nil
        startFailures = 0
        rebuild()
    }

    public func playNext(_ items: [Item]) {
        let wasEmpty = queue.current == nil
        queue.playNext(items)
        wasEmpty ? rebuild() : refreshFollowing()
    }

    public func addToQueue(_ items: [Item]) {
        let wasEmpty = queue.current == nil
        queue.append(items)
        wasEmpty ? rebuild() : refreshFollowing()
    }

    public func remove(_ id: Int) {
        let wasCurrent = queue.current?.id == id
        let ended = queue.remove(id)
        if ended {
            // The last track was removed while playing: the queue has ended (the track before
            // it doesn't start again by itself).
            rebuild(autoplay: false, load: false)
        } else {
            wasCurrent ? rebuild() : refreshFollowing()
        }
    }

    public func move(_ id: Int, to: Int) {
        queue.move(id, to: to)
        refreshFollowing()
    }

    public func jump(_ id: Int) {
        if queue.current?.id != id { noteMovedOn() }
        queue.jump(id)
        retriedEntry = nil
        startFailures = 0
        rebuild()
    }

    public func next() {
        noteMovedOn()
        if let room = remote as? any RemoteQueuePlayback, room.skip(forward: true) { return }
        skipForward()
    }

    /// A thumbs down has reached the server (MUSIC-25). On a station the song leaves the queue and,
    /// if it's the one playing, the next track starts. An album or the listener's own playlist
    /// carries on as it was: the song stays in those.
    public func thumbedDown(_ id: Int64) {
        guard source?.isStation == true, queue.entries.contains(where: { $0.item.id == id }) else { return }
        // A top-up on its way was asked for before the thumbs down, and could bring the song back.
        refillGeneration += 1
        refilling = false
        let wasCurrent = queue.current?.item.id == id
        if wasCurrent { noteMovedOn() } // the listener's own skip: it steers a radio
        let ended = queue.removeAll(of: id)
        guard wasCurrent else {
            refreshFollowing()
            topUpRadio()
            return
        }
        retriedEntry = nil
        startFailures = 0
        if ended {
            // Nothing left after it: stops rather than plays the song on. A radio carries on when
            // its next tracks come.
            rebuild(autoplay: false, load: false)
            waitForRadio()
        } else {
            rebuild()
            topUpRadio()
        }
    }

    /// Moves on to the next track (Next, or a track that wouldn't play).
    private func skipForward() {
        let i = queue.skipIndex
        guard i >= 0 else { topUpRadio(); return } // a radio's next tracks may be on their way
        // The next track is already preloaded: move on to it rather than start it again.
        let items = player.items()
        if remote == nil, items.count >= 2, let cur = player.currentItem, items[0] === cur,
           sessions[ObjectIdentifier(items[1])]?.entry == queue.entries[i].id, items[1].status != .failed {
            cancelFade()
            report("paused")
            endSession(for: cur) // reports where it was skipped, and isn't counted as finished
            retriedEntry = nil
            player.advanceToNextItem()
            if !playing { resume() }
            return
        }
        queue.setIndex(i)
        rebuild()
    }

    public func previous() {
        if time > 3 { seek(0); return }
        if let room = remote as? any RemoteQueuePlayback, room.skip(forward: false) { return }
        queue.setIndex(max(0, queue.index - 1))
        rebuild()
    }

    public func toggle() {
        if let remote {
            // The remote device finished the queue: play it again from the current track.
            if remoteQueueEnded { rebuild() } else { remote.toggle() }
            return
        }
        playing ? pause() : resume()
    }

    public func resume() {
        if let remote {
            if remoteQueueEnded { rebuild() } else { remote.resume() }
            return
        }
        // The queue played to the end (or the track failed): start the current entry again; a
        // queue put back from the device carries on where it stopped.
        if player.currentItem == nil, queue.current != nil {
            startFailures = 0
            let at = resumeAt ?? 0
            rebuild(at: at, resuming: resumeAfterLoss)
            return
        }
        userPaused = false
        activateAudioSession()
        player.play()
    }

    /// Pauses here, or on the Chromecast while casting. Video and live TV call this too.
    public func pause() {
        if let remote { remote.pause(); return }
        userPaused = true
        if connectionWait != nil { stopWaitingForConnection(); return }
        cancelFade()
        player.pause()
        savePosition()
    }

    public func seek(_ seconds: Double) {
        if let remote { remote.seek(seconds); time = seconds; return }
        // A queue put back from the device, not loaded yet: it starts from here.
        if player.currentItem == nil, resumeAt != nil { resumeAt = seconds }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600))
        time = seconds
        updateNowPlaying()
    }

    public func toggleShuffle() {
        queue.toggleShuffle()
        refreshFollowing()
    }

    public func cycleRepeat() {
        queue.cycleRepeat()
        refreshFollowing()
    }

    public func stop() {
        buffer.keep(only: [])
        connectionWait?.cancel()
        connectionWait = nil
        failingItem = nil
        cancelFade()
        pauseCheck?.cancel()
        pauseCheck = nil
        endRecovery()
        waitingTask?.cancel()
        waitingTask = nil
        waiting = false
        buildGeneration += 1
        let room = remote as? any RemoteQueuePlayback
        if room == nil { remote?.pause() }
        report("paused")
        for item in player.items() { endSession(for: item) }
        player.removeAllItems()
        queue = PlayQueue()
        // After the queue is gone: nothing carries on here. Signing out waits for this like the
        // sessions ending, while the sign-in still works.
        if let stopping = room?.queueStopped() {
            let key = UUID()
            ending[key] = Task { [weak self] in
                await stopping.value
                self?.ending[key] = nil
            }
        }
        newSource(nil)
        sleep = nil
        mixPoints.reset()
        playing = false
        time = 0
        duration = 0
        if !nowPlayingBorrowed { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
    }

    /// The person closed the player (the ✕ on the bar): stops as `stop()` does, and the queue
    /// isn't kept for the next launch either. (Signing out only stops: that music waits.)
    public func close() {
        stop()
        saveTask?.cancel()
        // Noted as well as removed: a save from a moment ago may still be writing the file.
        UserDefaults.standard.set(saveOwner, forKey: Self.closedKey)
        UserDefaults.standard.removeObject(forKey: Self.positionKey)
        try? FileManager.default.removeItem(at: Self.savedQueueFile)
    }

    /// Shows a short message in Now Playing (a track that wouldn't play, a Chromecast error).
    public func showError(_ message: String) {
        error = message
        errorTask?.cancel()
        errorTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.error = nil
        }
    }

    // MARK: - Player items

    private func makeItem(_ entry: PlayQueue.Entry, preload: Bool) async -> AVPlayerItem? {
        if let local = downloads?.localURL(entry.item.id) {
            let item = AVPlayerItem(url: local)
            streamed[entry.id] = nil
            // Loudness kept when it was downloaded (or fetched since).
            let g = downloads?.gains(entry.item.id)
            sessions[ObjectIdentifier(item)] = Loaded(entry: entry.id, session: "", trackGain: g?.track, albumGain: g?.album, peak: g?.peak)
            watch(item)
            await applyLevel(item)
            return item
        }
        guard let client = app.client, !app.isOffline else { return nil }
        // The context goes with preloads too: the play counts once the track starts (MUSIC-17).
        // On a slow connection music comes at most at 320 kbps: lossless files (FLAC, ~1.5 Mbps)
        // are converted to AAC, so the song doesn't run out part-way. After five minutes the
        // next song tries the full quality again (and drops back if it's still slow).
        if preload, slowConnection, let since = slowSince, Date().timeIntervalSince(since) > 300 {
            slowConnection = false
            slowSince = nil
        }
        let maxKbps = slowConnection ? Self.lightKbps : nil
        guard let s = try? await client.startPlayback(body: .json(.init(itemId: entry.item.id, startMs: 0, maxBitrateKbps: maxKbps, preload: preload,
                                                                         profile: AppleDeviceProfile.current(),
                                                                         context: entry.playContext))).ok.body.json,
              let url = app.absolute(s.url) else { return nil }
        if preload, killNextPreload {
            killNextPreload = false
            _ = try? await client.stopPlayback(path: .init(sessionId: s.id))
        }
        let hls = url.path().hasSuffix(".m3u8")
        // All in memory already (it was next, and is loaded again): played from there.
        let item = buffer.item(for: entry.id) ?? AVPlayerItem(url: url)
        if !hls, !buffer.isComplete(entry.id) {
            buffer.fetch(entry: entry.id, from: url, seconds: Double(entry.item.durationMs ?? 0) / 1000)
        }
        let converted = StreamedAudio(s.decision)
        streamed[entry.id] = converted
        sessions[ObjectIdentifier(item)] = Loaded(entry: entry.id, session: s.id, trackGain: s.trackGainDb, albumGain: s.albumGainDb, peak: s.peak,
                                                  hls: hls, capped: maxKbps != nil, light: maxKbps != nil && converted != nil)
        watch(item)
        // The level is set before the item reaches the player: the first sample is levelled.
        await applyLevel(item)
        return item
    }

    /// Notices when an item fails to load (a dropped connection, a stale address).
    private func watch(_ item: AVPlayerItem) {
        let id = ObjectIdentifier(item)
        itemObservers[id] = item.observe(\.status) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor in self?.itemFailed(id) }
        }
    }

    /// The current track failed: try once more from where it was (with a fresh session at the
    /// current address), then move on to the next track.
    private func itemFailed(_ id: ObjectIdentifier) {
        guard remote == nil else { return }
        // The track lined up next failed while it waited (its session ended, say): load it
        // again with a fresh session shortly, rather than skip it when its turn comes.
        let items = player.items()
        if items.count >= 2, ObjectIdentifier(items[1]) == id {
            endSession(for: items[1])
            player.remove(items[1])
            preloadFailures += 1
            preloadRetryAt = Date().addingTimeInterval(min(60, 2 * pow(2, Double(min(preloadFailures, 6) - 1))))
            return
        }
        guard let item = player.currentItem, ObjectIdentifier(item) == id, let entry = queue.current else { return }
        guard failingItem != id else { return } // already being handled
        failingItem = id
        stallTask?.cancel()
        stallTask = nil
        stallItem = nil
        pauseCheck?.cancel()
        pauseCheck = nil
        let at = time
        // The song is all in memory: it carries on from there, with no need of the server.
        if let url = (item.asset as? AVURLAsset)?.url, !SongBuffer.isMemory(url), buffer.isComplete(entry.id) {
            playFromMemory(item, entry: entry.id, at: at)
            return
        }
        beginRecovery() // until the track plays again
        let gen = buildGeneration
        Task {
            // The network may have changed under us: the addresses are checked again first.
            let reached = await app.serverReachable()
            guard gen == buildGeneration, queue.current?.id == entry.id, remote == nil,
                  player.currentItem.map(ObjectIdentifier.init) == id else { return }
            // The server can't be reached (the phone between networks, say): wait for it and
            // carry on from here, rather than skip the track.
            guard reached else { waitForConnection(at: at); return }
            if retriedEntry != entry.id {
                retriedEntry = entry.id
                rebuild(at: at, resuming: true)
                return
            }
            gaveUp(on: entry)
        }
    }

    /// The current track failed again after its retry: say so and move on.
    private func gaveUp(on entry: PlayQueue.Entry) {
        showError(t("Couldn't play {title}.", ["title": entry.item.title]))
        if queue.skipIndex >= 0 {
            beginRecovery()
            skipForward() // not the listener's skip: the radio isn't steered by it
        } else {
            cancelFade()
            for item in player.items() { endSession(for: item) }
            player.removeAllItems()
            playing = false
            updateNowPlaying()
            endRecovery()
            waitForRadio()
        }
    }

    // MARK: - Songs held in memory

    /// Only the song playing and the next one stay in memory.
    private func keepBuffered() {
        let fi = queue.followingIndex
        let next = queue.entries.indices.contains(fi) ? queue.entries[fi].id : nil
        buffer.keep(only: Set([queue.current?.id, next].compactMap { $0 }))
    }

    /// A song is all in memory. The next one, waiting its turn as a stream, is swapped for it
    /// (with its server session, so the play still counts); the song playing stays on its
    /// stream, and moves to memory only if that's lost.
    private func songBuffered(_ entry: Int) {
        guard remote == nil, fadeTask == nil else { return }
        let items = player.items()
        guard items.count >= 2, let cur = player.currentItem, items[0] === cur else { return }
        let next = items[1]
        guard sessions[ObjectIdentifier(next)]?.entry == entry, let url = (next.asset as? AVURLAsset)?.url,
              !url.isFileURL, !SongBuffer.isMemory(url), duration - time > 10,
              let record = sessions[ObjectIdentifier(next)], let mem = buffer.item(for: entry) else { return }
        sessions[ObjectIdentifier(mem)] = record
        Task {
            await applyLevel(mem)
            let now = player.items()
            guard remote == nil, fadeTask == nil, now.count >= 2, now[0] === cur, now[1] === next, player.currentItem === cur else {
                sessions.removeValue(forKey: ObjectIdentifier(mem))
                return
            }
            sessions.removeValue(forKey: ObjectIdentifier(next))
            itemObservers.removeValue(forKey: ObjectIdentifier(next))
            watch(mem)
            player.remove(next)
            player.insert(mem, after: cur)
        }
    }

    /// The song playing lost its stream, and it's all in memory: it carries on from there at
    /// the same point, on the same server session.
    private func playFromMemory(_ item: AVPlayerItem, entry: Int, at: Double) {
        guard let record = sessions[ObjectIdentifier(item)], let mem = buffer.item(for: entry) else { return }
        reportProblem(item, "stream lost; playing on from memory")
        sessions[ObjectIdentifier(mem)] = record
        Task {
            await applyLevel(mem)
            guard remote == nil, player.currentItem === item else {
                sessions.removeValue(forKey: ObjectIdentifier(mem))
                return
            }
            // Its record moves over, so leaving the old item isn't counted as the song's end.
            sessions.removeValue(forKey: ObjectIdentifier(item))
            itemObservers.removeValue(forKey: ObjectIdentifier(item))
            watch(mem)
            player.insert(mem, after: item)
            player.remove(item)
            await player.seek(to: CMTime(seconds: at, preferredTimescale: 600))
            time = at
            if playing, !userPaused {
                activateAudioSession()
                player.play()
            }
        }
    }

    // MARK: - Quality for the connection

    /// The bitrate music is asked for on a slow connection (the server converts what's above it).
    static let lightKbps = 320
    /// A connection this fast plays any song at its own quality (lossless is about 1.5 Mbps).
    static let fastKbps = 3000.0

    /// A song download's speed. Slower than half as much again as the song's own bitrate (the
    /// song plays while it downloads, and the stream shares the connection): the connection is
    /// slow. Fast enough for lossless: it isn't.
    private func speedMeasured(_ entry: Int, kbps: Double, songKbps: Double?) {
        if !slowConnection, let songKbps, kbps < songKbps * 1.5 {
            setSlow(true)
        } else if slowConnection, kbps >= Self.fastKbps {
            setSlow(false)
        }
    }

    /// Another network: the full quality is tried again (a slow one is soon noticed).
    private func networkChanged() {
        if slowConnection { setSlow(false) }
    }

    private func setSlow(_ slow: Bool) {
        guard slowConnection != slow else { return }
        slowConnection = slow
        slowSince = slow ? Date() : nil
        // Already held up waiting for data: the lighter quality at once.
        if slow, playing, player.timeControlStatus == .waitingToPlayAtSpecifiedRate, let item = player.currentItem, canLighten(item) {
            lighten(item)
            return
        }
        // The song playing carries on as it is; the next one comes at the quality for the
        // connection now.
        _ = requeueNext()
    }

    /// A song streaming at its own quality, not yet all in memory.
    private func canLighten(_ item: AVPlayerItem) -> Bool {
        guard remote == nil, connectionWait == nil, fadeTask == nil, player.currentItem === item,
              let l = sessions[ObjectIdentifier(item)], !l.session.isEmpty, !l.capped, !l.hls,
              let url = (item.asset as? AVURLAsset)?.url, !SongBuffer.isMemory(url) else { return false }
        return !buffer.isComplete(l.entry)
    }

    /// The song playing carries on at the lighter quality from where it is.
    private func lighten(_ item: AVPlayerItem) {
        reportProblem(item, "slow connection; lighter quality from here")
        rebuild(at: time, resuming: true)
    }

    /// The next song, lined up at the quality for a connection it no longer has, is loaded again
    /// (unless it's all in memory at its own quality already, or its turn is too near).
    private func requeueNext() -> Bool {
        let items = player.items()
        guard remote == nil, fadeTask == nil, items.count >= 2, let l = sessions[ObjectIdentifier(items[1])],
              !l.session.isEmpty, duration - time > 20 else { return false }
        // Slow: one asked for at its own quality, unless it's all here already. Fast again:
        // one that came converted.
        guard slowConnection ? !l.capped && !buffer.isComplete(l.entry) : l.light else { return false }
        buffer.drop(l.entry)
        endSession(for: items[1])
        player.remove(items[1])
        refreshFollowing()
        return true
    }

    /// The stream was lost and the server can't be reached: the track waits where it stopped
    /// (still showing as playing) and carries on from there once the server answers. After a
    /// minute offline it moves on to music on the device, if there is any; after ten minutes it
    /// stops, and Play carries on from where the track stopped.
    private func waitForConnection(at: Double) {
        guard remote == nil, queue.current != nil else { return }
        connectionWait?.cancel()
        cancelFade()
        buildGeneration += 1 // what was under way for the lost stream is dropped
        let gen = buildGeneration
        failingItem = nil
        for item in player.items() { endSession(for: item) }
        player.removeAllItems()
        time = at
        resumeAt = at
        resumeAfterLoss = true
        playing = true
        waiting = true
        updateNowPlaying()
        savePosition()
        beginRecovery()
        connectionWait = Task { [weak self] in
            let since = Date()
            var pause = 2.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(pause))
                guard let self, !Task.isCancelled, gen == self.buildGeneration else { return }
                let reached = await self.app.serverReachable()
                guard !Task.isCancelled, gen == self.buildGeneration, self.remote == nil else { return }
                if reached {
                    self.connectionWait = nil
                    self.waiting = false
                    self.rebuild(at: at, resuming: true)
                    return
                }
                let waited = Date().timeIntervalSince(since)
                if waited > 60, self.app.isOffline, let i = self.nextPlayable(),
                   self.downloads?.localURL(self.queue.entries[i].item.id) != nil {
                    self.connectionWait = nil
                    self.waiting = false
                    self.queue.setIndex(i)
                    self.rebuild()
                    return
                }
                if waited > 600 {
                    self.stopWaitingForConnection()
                    return
                }
                pause = min(pause * 1.5, 15)
            }
        }
    }

    /// Stops waiting for the server: paused where the track stopped, and Play carries on from there.
    private func stopWaitingForConnection() {
        connectionWait?.cancel()
        connectionWait = nil
        waiting = false
        playing = false
        updateNowPlaying()
        savePosition()
        endRecovery()
    }

    /// The player paused, and the listener didn't ask it to. The system pauses it for a call,
    /// Siri or an alarm (an interruption), or when the headphones or car it played on go away,
    /// and those stand. Anything else (seen on iPhones, part-way through a track, with the
    /// app in the background) is the player giving up on the stream: it's told to the server's
    /// log and the track carries on, or is loaded again from where it stopped. Meanwhile it
    /// still counts as playing. Returns whether the pause is being checked.
    private func pausedByItself() -> Bool {
        guard !userPaused, let item = player.currentItem, item.status != .unknown else { return false }
        let t = player.currentTime().seconds, d = item.duration.seconds
        // The end of the last track (or one about to move on) isn't a stop.
        guard t.isFinite, !d.isFinite || d - t > 1.5 else { return false }
        if pauseCheck != nil { return true }
        let id = ObjectIdentifier(item)
        beginRecovery()
        pauseCheck = Task { [weak self] in
            // An interruption or a lost route is announced around the pause, not always before.
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            self.pauseCheck = nil
            let current = self.player.currentItem.map(ObjectIdentifier.init) == id
            let explained = self.userPaused || self.interruptedAt != nil || Date().timeIntervalSince(self.routeLostAt) < 3
            guard current, !explained, self.remote == nil, self.player.timeControlStatus == .paused else {
                // A reason after all (or it carried on): as any pause.
                self.endRecovery()
                self.statusChanged(self.player.timeControlStatus, checked: true)
                return
            }
            self.reportProblem(item, "paused by itself")
            if item.status == .failed || item.error != nil {
                self.itemFailed(id)
                return
            }
            // Asked to carry on; if it won't within a few seconds, loaded again from here.
            self.activateAudioSession()
            self.player.play()
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, self.player.currentItem.map(ObjectIdentifier.init) == id, !self.userPaused,
                  self.player.timeControlStatus != .playing else { return }
            self.itemFailed(id)
        }
        return true
    }

    /// Tells the server's log what went wrong with a track's stream (once per item and kind):
    /// the reason is otherwise only on the phone.
    private func reportProblem(_ item: AVPlayerItem, _ what: String) {
        let id = ObjectIdentifier(item)
        guard reported[id, default: []].insert(what).inserted,
              let s = sessions[id], !s.session.isEmpty, let client = app.client else { return }
        if reported.count > 50 { reported = reported.filter { k, _ in player.items().contains { ObjectIdentifier($0) == k } } }
        let pos = Int64(max(0, (item === player.currentItem ? player.currentTime().seconds : 0)) * 1000)
        var detail = VideoPlayback.failureDetail(item)
        let buffered = item.loadedTimeRanges.map { $0.timeRangeValue }.map { String(format: "%.0f–%.0f s", $0.start.seconds, $0.end.seconds) }
        if !buffered.isEmpty { detail += (detail.isEmpty ? "" : "; ") + "buffered " + buffered.joined(separator: ", ") }
        #if os(iOS)
        if UIApplication.shared.applicationState == .background { detail += (detail.isEmpty ? "" : "; ") + "in the background" }
        #endif
        let message = detail.isEmpty ? "Music: \(what)" : "Music: \(what) [\(detail)]"
        Task { _ = try? await client.reportPlayback(path: .init(sessionId: s.session), body: .json(.init(positionMs: pos, state: .error, error: message))) }
    }

    private func beginRecovery() {
        #if os(iOS)
        guard recoveryTask == .invalid else { return }
        recoveryTask = UIApplication.shared.beginBackgroundTask(withName: "Music") { [weak self] in
            MainActor.assumeIsolated { self?.endRecovery() }
        }
        #endif
    }

    private func endRecovery() {
        #if os(iOS)
        guard recoveryTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(recoveryTask)
        recoveryTask = .invalid
        #endif
    }

    private func endSession(for item: AVPlayerItem) {
        itemObservers.removeValue(forKey: ObjectIdentifier(item))
        guard let s = sessions.removeValue(forKey: ObjectIdentifier(item)), !s.session.isEmpty else { return }
        let pos = item === player.currentItem ? Int64(max(0, player.currentTime().seconds) * 1000) : 0
        let client = app.client
        let key = UUID()
        ending[key] = Task { [weak self] in
            _ = try? await client?.reportPlayback(path: .init(sessionId: s.session), body: .json(.init(positionMs: pos, state: .paused)))
            _ = try? await client?.stopPlayback(path: .init(sessionId: s.session))
            self?.ending[key] = nil
        }
    }

    /// Waits for the sessions being ended to reach the server, for a few seconds at most (an
    /// unreachable server doesn't hold up signing out).
    public func sessionsEnded(within limit: Duration = .seconds(3)) async {
        let deadline = ContinuousClock.now + limit
        while !ending.isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Replaces everything in the player with the current entry and what follows it.
    /// `autoplay` false loads it paused; `load` false only clears the player (the queue ended).
    /// `resuming` carries a track on where it stopped (after a lost stream): if it won't start
    /// because the server can't be reached, it waits for the server rather than skip the track.
    private func rebuild(at start: Double = 0, autoplay: Bool = true, load: Bool = true, resuming: Bool = false) {
        resumeAt = nil
        resumeAfterLoss = false
        failingItem = nil
        if connectionWait != nil {
            connectionWait?.cancel()
            connectionWait = nil
            waiting = false
        }
        // A room picked before anything played takes it from the first note.
        if remote == nil, load, willPlayHere?() == true { return }
        cancelFade()
        buildGeneration += 1
        let gen = buildGeneration
        remoteQueueEnded = false
        radioRanOut = false
        report("paused")
        for item in player.items() { endSession(for: item) }
        player.removeAllItems()
        time = start
        duration = Double(queue.current?.item.durationMs ?? 0) / 1000
        keepBuffered()
        guard let entry = queue.current else { playing = false; updateNowPlaying(); return }
        guard load else {
            remote?.pause()
            playing = false
            time = 0
            updateNowPlaying()
            return
        }
        if !autoplay { playing = false }
        updateNowPlaying()
        if let remote {
            remote.play(entry.item, at: start, context: entry.playContext)
            return
        }
        Task {
            guard let item = await makeItem(entry, preload: false) else {
                guard gen == buildGeneration, queue.current?.id == entry.id, remote == nil else { return }
                if resuming, autoplay, await !app.serverReachable() {
                    guard gen == buildGeneration, queue.current?.id == entry.id, remote == nil else { return }
                    waitForConnection(at: start)
                    return
                }
                startFailed(entry, autoplay: autoplay)
                return
            }
            // Skipped again (or casting) while the session started: end it rather than leak it.
            guard gen == buildGeneration, queue.current?.id == entry.id, remote == nil else {
                endSession(for: item)
                return
            }
            startFailures = 0
            player.insert(item, after: nil)
            if start > 0 { await player.seek(to: CMTime(seconds: start, preferredTimescale: 600)) }
            guard gen == buildGeneration else { return }
            if autoplay {
                resume()
            } else {
                playing = false
                updateNowPlaying()
            }
            refreshFollowing()
        }
    }

    /// A track wouldn't start (no session, or not downloaded while offline): say so and move
    /// on to the next track that can play, or stop.
    private func startFailed(_ entry: PlayQueue.Entry, autoplay: Bool) {
        showError(t("Couldn't play {title}.", ["title": entry.item.title]))
        startFailures += 1
        if startFailures < min(queue.entries.count, 10), let i = nextPlayable() {
            queue.setIndex(i)
            rebuild(autoplay: autoplay)
        } else {
            startFailures = 0
            playing = false
            updateNowPlaying()
            waitForRadio()
        }
    }

    /// The next entry worth trying after the current one: while the server can't be reached,
    /// the next downloaded track; otherwise the next track (wrapping with repeat on).
    private func nextPlayable() -> Int? {
        let n = queue.entries.count
        guard n > 1, queue.index >= 0 else { return nil }
        let offline = app.isOffline
        let wrap = queue.repeatMode != .off
        for step in 1..<n {
            let i = queue.index + step
            if i >= n && !wrap { break }
            let j = i % n
            if !offline || downloads?.localURL(queue.entries[j].item.id) != nil { return j }
        }
        return nil
    }

    // MARK: - Remote playback (Chromecast, D82)

    /// Asked as the queue's about to play on this device: true when something else (a room
    /// waiting for music) has taken it instead.
    @ObservationIgnored public var willPlayHere: (() -> Bool)?

    /// Set while the queue plays on another device: tracks go there one by one and transport
    /// commands are forwarded; this player keeps the queue. Cleared, playback carries on here.
    public var remote: (any RemotePlayback)? {
        didSet {
            guard (remote == nil) != (oldValue == nil) else { return }
            let at = time
            if remote != nil {
                cancelFade()
                player.pause()
                rebuild(at: at)
            } else if remoteQueueEnded {
                // The remote device played the queue to its end: nothing carries on here.
                remoteQueueEnded = false
                playing = false
                time = 0
                updateNowPlaying()
            } else if queue.current != nil {
                // Carries on here only if it was playing there.
                rebuild(at: at, autoplay: playing)
            }
        }
    }

    /// The remote device's state.
    public func remoteUpdate(playing: Bool, time: Double, duration: Double) {
        guard remote != nil else { return }
        self.playing = playing
        self.time = time
        if duration > 0 { self.duration = duration }
        notePlayedThrough()
        updateNowPlaying()
    }

    /// The remote device finished a track: on to what follows, as when a track ends here.
    public func remoteFinished() {
        guard remote != nil else { return }
        noteFinished(queue.current)
        let i = queue.followingIndex
        guard i >= 0 else {
            playing = false
            if sleep == .endOfTrack {
                sleep = nil
            } else if source?.radio != nil {
                waitForRadio()
                updateNowPlaying()
                return
            }
            remoteQueueEnded = true
            updateNowPlaying()
            return
        }
        queue.setIndex(i)
        rebuild()
        topUpRadio() // here the player's own track change doesn't do it
    }

    /// Makes sure the item after the current one is the entry that should follow.
    private func refreshFollowing() {
        if let room = remote as? any RemoteQueuePlayback { room.queueChanged(); return }
        let items = player.items()
        let fi = queue.followingIndex
        let want = queue.entries.indices.contains(fi) ? queue.entries[fi] : nil
        keepBuffered()
        // Drop queued items that no longer follow.
        for item in items.dropFirst() where sessions[ObjectIdentifier(item)]?.entry != want?.id || items.firstIndex(of: item) != 1 {
            endSession(for: item)
            player.remove(item)
        }
        guard let want, player.items().count == 1, let cur = player.currentItem, preloading != want.id else { return }
        preloading = want.id
        Task {
            let made = await makeItem(want, preload: true)
            if preloading == want.id { preloading = nil }
            guard let item = made else {
                // Try again later (the current track keeps playing meanwhile): 2, 4, 8… s, up to a minute.
                preloadFailures += 1
                preloadRetryAt = Date().addingTimeInterval(min(60, 2 * pow(2, Double(min(preloadFailures, 6) - 1))))
                return
            }
            // The queue changed while it loaded (play next, shuffle, a move or a removal), or the
            // current track was loaded again (a retry): this one no longer fits, so drop it and
            // preload what follows now. (A rebuild's own preload of the same track waited for
            // this one, so nothing else would queue it and the next track started with a gap.)
            let fi = queue.followingIndex
            guard remote == nil, player.currentItem === cur, player.items().count == 1,
                  queue.entries.indices.contains(fi), queue.entries[fi].id == want.id else {
                endSession(for: item)
                if remote == nil, player.currentItem != nil { refreshFollowing() }
                return
            }
            // (Failures are counted until the track starts, so one that keeps failing backs off.)
            player.insert(item, after: cur)
            // It failed while loading (a dead address): load it again shortly.
            if item.status == .failed {
                itemFailed(ObjectIdentifier(item))
            } else if requeueNext() {
                // The connection's speed changed while it loaded: loaded again at the quality for it.
            } else if buffer.isComplete(want.id) {
                songBuffered(want.id) // all in memory before it was lined up
            }
        }
    }

    /// Retries a preload that failed, once its pause is up.
    private func retryPreloadIfDue() {
        guard remote == nil, preloadFailures > 0, preloading == nil, Date() >= preloadRetryAt,
              player.currentItem != nil, player.items().count == 1, queue.followingIndex >= 0 else { return }
        refreshFollowing()
    }

    private func currentItemChanged(previous: ObjectIdentifier?) {
        if let previous { itemObservers.removeValue(forKey: previous) }
        // A track that played to its end still has its session here: skips, rebuilds and
        // stops end theirs before the player lets go of the item.
        let ended = previous.map { sessions[$0] != nil } ?? false
        // Played to its end (a crossfade hands over at the end too): played through.
        if let previous, ended, let s = sessions[previous] { noteFinished(queue.entries.first { $0.id == s.entry }) }
        // Sleep at the end of the track: checked before the crossfade hand-over, and pause()
        // stops the fading tail too.
        if ended, sleep == .endOfTrack, player.currentItem != nil {
            sleep = nil
            pause()
        }
        // Fading out on the crossfade player: its session ends when the fade does.
        if let previous, previous == fadingFrom, let s = sessions.removeValue(forKey: previous) {
            fadedSession = (s, duration)
            afterTrackChange()
            return
        }
        // The previous track finished (or was skipped): close its session.
        if let previous, let s = sessions[previous], s.session.isEmpty {
            // A downloaded track: count the play (if most of it played) for the next sync.
            sessions.removeValue(forKey: previous)
            if let e = queue.entries.first(where: { $0.id == s.entry }), duration > 0, time >= duration * 0.5 {
                downloads?.recordProgress(itemID: e.item.id, positionMs: Int64(time * 1000), watched: true)
            }
        } else if let previous, let s = sessions.removeValue(forKey: previous) {
            let client = app.client
            let durMs = Int64(duration * 1000)
            Task {
                _ = try? await client?.reportPlayback(path: .init(sessionId: s.session), body: .json(.init(positionMs: durMs, state: .paused)))
                _ = try? await client?.stopPlayback(path: .init(sessionId: s.session))
            }
        }
        guard player.currentItem != nil else {
            guard ended, remote == nil, queue.current != nil else { return }
            let fi = queue.followingIndex
            if fi >= 0 {
                // Nothing was lined up after it (its preload failed or was still loading):
                // start the next track now rather than stop mid-album.
                queue.setIndex(fi)
                if sleep == .endOfTrack {
                    sleep = nil
                    rebuild(autoplay: false)
                } else {
                    // Waits for the server if it can't be reached, rather than skip on.
                    rebuild(resuming: true)
                }
            } else {
                // Reached the end of the queue; a sleep timer for the end of the track is done too.
                // (Paused too: left waiting for an item, the player counted as playing.)
                player.pause()
                playing = false
                if sleep == .endOfTrack {
                    sleep = nil
                } else {
                    waitForRadio()
                }
                updateNowPlaying()
            }
            return
        }
        afterTrackChange()
    }

    private func afterTrackChange() {
        guard let item = player.currentItem, let s = sessions[ObjectIdentifier(item)] else { return }
        // The queue moves to the item's entry first, so a failure below is that track's (it
        // used to restart the previous track at its end).
        if let i = queue.entries.firstIndex(where: { $0.id == s.entry }), i != queue.index { queue.setIndex(i) }
        // A new track gets its own retry.
        if retriedEntry != s.entry { retriedEntry = nil }
        if failingItem != ObjectIdentifier(item) { failingItem = nil }
        keepBuffered()
        time = max(0, player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0)
        duration = Double(queue.current?.item.durationMs ?? 0) / 1000
        // A fresh observer for each track (see installTimeObserver).
        installTimeObserver()
        // A preloaded track that failed while waiting its turn: a fresh session, from the start.
        if item.status == .failed { itemFailed(ObjectIdentifier(item)); return }
        preloadFailures = 0
        preloadRetryAt = .distantPast
        // The queue changed since it was loaded (now in an album run, or not): level it again.
        if s.trackID != nil, abs(levelGain(s) - s.gain) > 0.001 { Task { await applyLevel(item) } }
        report("playing")
        updateNowPlaying()
        refreshFollowing()
        topUpRadio()
        guestDJ()
    }

    /// After every third of your own tracks, asks the DJ for one to play next.
    private func guestDJ() {
        guard let dj, !djBusy, let cur = queue.current else { return }
        if cur.dj != nil { djCount = 0; return }
        djCount += 1
        let nextIsDJ = queue.upcoming.first?.dj != nil
        guard djCount >= 3, !nextIsDJ, let client = app.client, !app.isOffline else { return }
        djBusy = true
        let exclude = queue.stationExclude()
        Task {
            defer { djBusy = false }
            guard let pick = try? await client.musicDJ(body: .json(.init(trackId: cur.item.id, mode: .init(rawValue: dj.rawValue)!, exclude: exclude))).ok.body.json,
                  queue.current?.id == cur.id else { return }
            queue.playNext([pick], dj: dj.rawValue)
            djCount = 0
            refreshFollowing()
        }
    }

    // MARK: - Stations, sleep and levelling

    /// Something else plays (or nothing): a new station starts with nothing learnt.
    private func newSource(_ s: Source?) {
        source = s
        sourceGeneration += 1
        radioRanOut = false
        steering = RadioSteering()
        playedThrough = nil
    }

    /// The entry, when it's a track the radio playing queued (not one queued by hand or the DJ's).
    private func radioEntry(_ e: PlayQueue.Entry?) -> PlayQueue.Entry? {
        guard source?.radio != nil, let e, e.fromStation else { return nil }
        return e
    }

    /// The listener moved on from the current track (Next, or another track picked): a quick
    /// skip on a radio steers it, and two in a row top it up early.
    private func noteMovedOn() {
        guard let e = radioEntry(queue.current) else { return }
        let d = duration > 0 ? duration : Double(e.item.durationMs ?? 0) / 1000
        if steering.movedOn(from: e.item.id, at: time, duration: d) { topUpRadio(early: true) }
    }

    /// The current track passed 80%: played through.
    private func notePlayedThrough() {
        guard let e = queue.current, playedThrough != e.id, RadioSteering.isPlayedThrough(at: time, duration: duration) else { return }
        noteFinished(e)
    }

    private func noteFinished(_ entry: PlayQueue.Entry?) {
        guard let e = radioEntry(entry) else { return }
        playedThrough = e.id
        steering.finish(e.item.id)
    }

    /// Continues a radio station when fewer than five tracks are left. `early` (two quick
    /// skips in a row) asks now and replaces the station's tracks still to come, so it
    /// changes course at once rather than after what's already queued. Stations never end: the
    /// server comes round to tracks again once everything has played, so whatever it sends is
    /// queued, repeats included; a top-up that fails or brings nothing is tried again at the
    /// next track.
    private func topUpRadio(early: Bool = false) {
        guard var radio = source?.radio, !app.isOffline else { return }
        guard early || (!refilling && queue.entries.count - queue.index <= 5) else { return }
        refilling = true
        refillGeneration += 1
        let gen = refillGeneration
        let run = sourceGeneration
        radio.exclude = queue.stationExclude()
        steering.apply(to: &radio)
        radio.limit = 25
        if early { steering.toppedUp() }
        // Top-ups keep the station's context, whatever the response says.
        let from = PlayQueue.FromStation(context: source?.context)
        Task {
            defer { if gen == refillGeneration { refilling = false } }
            guard let st = try? await app.radio(radio), run == sourceGeneration, gen == refillGeneration, !st.items.isEmpty else { return }
            let wasEmpty = queue.current == nil
            if early, !wasEmpty {
                queue.replaceUpcomingStation(with: st.items, from: from)
            } else {
                queue.append(st.items, from: from)
            }
            if radioRanOut {
                // The queue had ended waiting for this: on to the first of what came (loading an
                // empty queue already starts there).
                if !wasEmpty { queue.setIndex(queue.skipIndex) }
                rebuild()
            } else {
                wasEmpty ? rebuild() : refreshFollowing()
            }
        }
    }

    /// The queue has ended. On a radio that's not the end: keeps asking for more until it comes
    /// (2, 4, 8… seconds, up to a minute), or something else plays.
    private func waitForRadio() {
        guard source?.radio != nil else { return }
        radioRanOut = true
        topUpRadio()
        radioRetry?.cancel()
        let run = sourceGeneration
        radioRetry = Task { [weak self] in
            var wait = 2.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self, self.radioRanOut, run == self.sourceGeneration else { return }
                self.topUpRadio()
                wait = min(60, wait * 2)
            }
        }
    }

    private func scheduleSleep() {
        sleepTask?.cancel()
        guard case let .at(date) = sleep else { return }
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            self.pause()
            self.sleep = nil
        }
    }

    // MARK: - Crossfade

    /// A few times a second: when the track is about to end, a second player takes over its
    /// tail and fades it out while the queue moves on and fades in.
    private func maybeCrossfade() {
        let secs = Double(crossfade)
        #if os(macOS)
        // AirPlay carries this player only: the crossfade's second player would be heard here.
        guard !airPlaying else { return }
        #endif
        guard secs > 0 else { return }
        fetchMixPoints()
        // Starts a few seconds early: the tail loads, lines up and runs silently in step, then
        // takes over exactly `secs` before the end, or at the server's mix-out point (loading can
        // take seconds on a slow server).
        // A sleep timer for the end of the track lets it play out (as on the web and Android).
        guard fadeTask == nil, playing, duration > secs * 3, sleep != .endOfTrack,
              player.items().count >= 2, let item = player.currentItem, let url = (item.asset as? AVURLAsset)?.url else { return }
        // Consecutive tracks of one album stay gapless.
        if let s = sessions[ObjectIdentifier(item)], let i = queue.entries.firstIndex(where: { $0.id == s.entry }), albumContinues(at: i) { return }
        let begun = time
        guard SmartCrossfade.shouldPrepare(time: time, duration: duration, secs: secs, points: outgoingPoints(item, from: begun)) else { return }
        let tail = buffer.item(for: url) ?? AVPlayerItem(url: url)
        // The same level (a boost too), with a tap of its own (a tap can't serve two items).
        if let l = sessions[ObjectIdentifier(item)], let trackID = l.trackID {
            tail.audioMix = mix(trackID: trackID, gain: l.gain, eq: equalizer.enabled && !l.hls)
        }
        let f = AVPlayer(playerItem: tail)
        f.automaticallyWaitsToMinimizeStalling = false
        #if os(macOS)
        f.audioOutputDeviceUniqueID = player.audioOutputDeviceUniqueID
        #endif
        fader = f
        fadingFrom = ObjectIdentifier(item)
        fadeTask = Task { [weak self] in
            // Load the tail paused, line it up with where the track is, then start it there.
            var waits = 0
            while tail.status == .unknown, waits < 80, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(25))
                waits += 1
            }
            guard let self, !Task.isCancelled else { return }
            guard tail.status == .readyToPlay, self.player.currentItem === item else { self.endFade(); return }
            // Loading starts seconds ahead, so there's room to line up generously.
            var lead = 1.0
            var lined = false
            for _ in 0..<3 {
                let target = self.player.currentTime().seconds + lead
                guard target.isFinite, target < self.duration - 0.5 else { break }
                _ = await f.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                // Preroll fills the tail's buffers so it starts the moment it's asked to (only
                // allowed once the player is ready, or AVFoundation throws).
                if f.status == .readyToPlay, f.rate == 0 { _ = await f.preroll(atRate: 1) }
                guard !Task.isCancelled else { return }
                guard self.player.currentItem === item else { break }
                let wait = target - self.player.currentTime().seconds
                if wait >= -0.02 {
                    if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                    lined = true
                    break
                }
                lead *= 2 // the seek took longer than allowed for: try again further ahead
            }
            guard !Task.isCancelled else { return }
            // The track ended while the tail loaded (it has moved on by itself), or the tail
            // couldn't be lined up: no crossfade this time.
            guard lined, self.player.currentItem === item else { self.endFade(); return }
            f.volume = 0 // silent until the hand-over
            f.play()
            waits = 0
            while f.timeControlStatus != .playing, waits < 40, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(25))
                waits += 1
            }
            guard !Task.isCancelled else { return }
            // Hand over only once the tail is audibly playing, and only from the track it copies.
            guard f.timeControlStatus == .playing, self.player.currentItem === item else { self.endFade(); return }
            // In step and silent: hand over when the fade should begin (points that arrive
            // meanwhile count too).
            while self.player.currentTime().seconds < SmartCrossfade.handOver(duration: self.duration, secs: secs, points: self.outgoingPoints(item, from: begun)),
                  self.player.currentItem === item, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled else { return }
            guard self.player.currentItem === item, f.timeControlStatus == .playing else { self.endFade(); return }
            // Read before the hand-over, while both tracks are still in the player.
            let out = self.outgoingPoints(item, from: begun)
            let startAt = self.player.items().dropFirst().first.map { SmartCrossfade.incomingStart(self.points(for: $0, duration: nil)) } ?? 0
            f.volume = self.appVolume
            self.player.volume = 0
            self.player.advanceToNextItem()
            if startAt > 0 {
                // The next track comes in where its sound starts; it stays silent until it's there,
                // while the tail carries on at full volume.
                _ = await self.player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                guard !Task.isCancelled else { return }
            }
            // With points the fade ends where the outgoing track's sound does, and its tail stops there.
            let length = SmartCrossfade.fadeLength(from: f.currentTime().seconds, secs: secs, points: out)
            let steps = max(1, Int(length * 25))
            for i in 1...steps {
                if Task.isCancelled { break }
                let t = Double(i) / Double(steps)
                self.player.volume = self.appVolume * Float(sin(t * .pi / 2)) // equal power keeps the loudness steady
                f.volume = self.appVolume * Float(cos(t * .pi / 2))
                try? await Task.sleep(for: .milliseconds(40))
            }
            // Cancelled: cancelFade() has already tidied up (and a new fade may have started).
            if !Task.isCancelled { self.endFade() }
        }
    }

    /// Whether the entry at `i` and the one after it are tracks of one album (played gapless).
    private func albumContinues(at i: Int) -> Bool {
        guard queue.entries.indices.contains(i), queue.entries.indices.contains(i + 1), let a = queue.entries[i].item.parentId else { return false }
        return queue.entries[i + 1].item.parentId == a
    }

    /// Asks the server where the playing track and the next one mix (smart crossfades), once
    /// per track and crossfade length, unless they're tracks of one album. No answer (an older
    /// server, smart mixes off, no analysis) leaves the crossfade as it was.
    private func fetchMixPoints() {
        guard crossfade > 0, remote == nil, let cur = queue.current, !albumContinues(at: queue.index),
              let client = app.client, !app.isOffline else { return }
        let fi = queue.followingIndex
        var ids = [cur.item.id]
        if queue.entries.indices.contains(fi) { ids.append(queue.entries[fi].item.id) }
        let secs = crossfade
        let want = mixPoints.claim(ids, seconds: secs)
        guard !want.isEmpty else { return }
        let gen = mixPoints.generation
        Task {
            guard let r = try? await client.musicTransitions(body: .json(.init(ids: want, seconds: min(20, max(1, secs))))).ok.body.json else { return }
            mixPoints.store(r.items.map { ($0.id, CrossfadePoints(startMs: $0.startMs, mixOutMs: $0.mixOutMs, endMs: $0.endMs)) }, seconds: secs, generation: gen)
        }
    }

    /// The points of an item's track, if they make sense for its length. The sleep timer ending
    /// the track leaves its crossfade as it was.
    private func points(for item: AVPlayerItem, duration: Double?) -> CrossfadePoints? {
        guard sleep != .endOfTrack, let s = sessions[ObjectIdentifier(item)],
              let e = queue.entries.first(where: { $0.id == s.entry }) else { return nil }
        let d = duration ?? e.item.durationMs.map { Double($0) / 1000 }
        return mixPoints.points(for: e.item.id, seconds: crossfade, duration: d)
    }

    /// The playing track's points, while there's sound left to mix from (see SmartCrossfade.outgoing).
    private func outgoingPoints(_ item: AVPlayerItem, from time: Double) -> CrossfadePoints? {
        SmartCrossfade.outgoing(points(for: item, duration: duration > 0 ? duration : nil), from: time)
    }

    /// Stops a crossfade in progress: the fading tail goes quiet and the queue plays at full volume.
    private func cancelFade() {
        guard fadeTask != nil || fader != nil else { return }
        fadeTask?.cancel()
        endFade()
    }

    private func endFade() {
        fader?.pause()
        fader = nil
        fadeTask = nil
        fadingFrom = nil
        player.volume = appVolume
        guard let (s, dur) = fadedSession else { return }
        fadedSession = nil
        if s.session.isEmpty {
            if let e = queue.entries.first(where: { $0.id == s.entry }) {
                downloads?.recordProgress(itemID: e.item.id, positionMs: Int64(dur * 1000), watched: true)
            }
            return
        }
        let client = app.client
        Task {
            _ = try? await client?.reportPlayback(path: .init(sessionId: s.session), body: .json(.init(positionMs: Int64(dur * 1000), state: .paused)))
            _ = try? await client?.stopPlayback(path: .init(sessionId: s.session))
        }
    }

    /// The levelling gain for an item (linear): automatic levelling uses album gain while an
    /// album plays in order, else track gain; quiet tracks are raised (through the tap) where
    /// the stream can take one.
    private func levelGain(_ l: Loaded) -> Double {
        let useAlbum: Bool
        switch levelling {
        case .off: return 1
        case .album: useAlbum = true
        case .track: useAlbum = false
        case .auto:
            let i = queue.entries.firstIndex { $0.id == l.entry }
            useAlbum = i.map { Loudness.useAlbumGain(albums: queue.entries.map(\.item.parentId), index: $0) } ?? false
        }
        return Loudness.gain(trackDb: l.trackGain, albumDb: l.albumGain, peak: l.peak, useAlbum: useAlbum, allowBoost: !l.hls)
    }

    /// Sets an item's level from its loudness, with the equaliser's tap when it's on. Awaited
    /// before the item is handed to the player, so playback starts at the right level (it
    /// used to start loud and drop once the mix arrived). A track whose audio takes too long
    /// to describe is levelled as soon as it can be.
    private func applyLevel(_ item: AVPlayerItem) async {
        let id = ObjectIdentifier(item)
        guard let l = sessions[id] else { return }
        if let trackID = l.trackID {
            setMix(item, trackID: trackID)
            return
        }
        let asset = item.asset
        let load = Task { try? await asset.loadTracks(withMediaType: .audio).first?.trackID }
        if let trackID = await Self.firstValue(of: load, within: 6) {
            guard sessions[id] != nil else { return }
            sessions[id]?.trackID = trackID
            setMix(item, trackID: trackID)
            return
        }
        // Slow to load: level it when it's known (it may start at the file's own level).
        Task {
            guard let trackID = await load.value, sessions[id] != nil else { return }
            sessions[id]?.trackID = trackID
            setMix(item, trackID: trackID)
        }
    }

    /// A task's value, or nil when it takes longer than `seconds` (the task carries on).
    nonisolated private static func firstValue<T: Sendable>(of task: Task<T?, Never>, within seconds: Double) async -> T? {
        let once = OSAllocatedUnfairLock(initialState: false)
        return await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
            let finish: @Sendable (T?) -> Void = { v in
                if once.withLock({ done in defer { done = true }; return !done }) { c.resume(returning: v) }
            }
            Task { finish(await task.value) }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                finish(nil)
            }
        }
    }

    private func setMix(_ item: AVPlayerItem, trackID: CMPersistentTrackID) {
        let id = ObjectIdentifier(item)
        guard let l = sessions[id] else { return }
        let gain = levelGain(l)
        sessions[id]?.gain = gain
        item.audioMix = mix(trackID: trackID, gain: gain, eq: equalizer.enabled && !l.hls)
    }

    /// An audio mix: the levelling volume (cuts), and a tap for the equaliser and for boosts
    /// (a mix's volume can't go above 1).
    private func mix(trackID: CMPersistentTrackID, gain: Double, eq: Bool) -> AVAudioMix {
        let p = AVMutableAudioMixInputParameters()
        p.trackID = trackID
        p.setVolume(Float(min(gain, 1)), at: .zero)
        if eq || gain > 1 { p.audioTapProcessor = equalizer.makeTap(gain: max(gain, 1)) }
        let mix = AVMutableAudioMix()
        mix.inputParameters = [p]
        return mix
    }


    /// Why the equaliser can't be heard right now, if it can't.
    public var equalizerNote: String? {
        if remote is any RemoteQueuePlayback { return t("The equaliser doesn't apply on Sonos: the speaker plays the music itself.") }
        if remote != nil { return t("The equaliser doesn't apply while casting: the speaker plays the music itself.") }
        if let item = player.currentItem, sessions[ObjectIdentifier(item)]?.hls == true {
            return t("This track streams in a format the equaliser can't adjust.")
        }
        if airPlaying { return t("The equaliser may not apply while playing over AirPlay.") }
        return nil
    }

    #if os(iOS)
    private func updateRoute() {
        airPlaying = AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }
    #endif

    #if os(iOS) || os(tvOS)
    /// A phone call, Siri or an alarm took the audio: carry on afterwards if the music was
    /// playing and the system says to.
    private func interrupted(_ type: AVAudioSession.InterruptionType?, shouldResume: Bool) {
        guard remote == nil else { return }
        switch type {
        case .began:
            interruptedAt = Date()
            interruptedWhilePlaying = playing || (!userPaused && player.currentItem != nil && player.timeControlStatus != .paused)
            cancelFade()
        case .ended:
            interruptedAt = nil
            let resume = interruptedWhilePlaying && shouldResume
            interruptedWhilePlaying = false
            guard resume, queue.current != nil else { return }
            activateAudioSession()
            if player.currentItem == nil { rebuild(at: time) } else { player.play() }
        default:
            break
        }
    }

    /// The system's media services restarted: every player item is gone, so load the
    /// current track again where it was.
    private func mediaServicesReset() {
        guard remote == nil, queue.current != nil else { return }
        rebuild(at: time, autoplay: playing)
    }
    #endif

    private func report(_ state: String) {
        guard let item = player.currentItem, let s = sessions[ObjectIdentifier(item)], !s.session.isEmpty, let client = app.client else { return }
        lastReport = Date()
        let pos = Int64(max(0, player.currentTime().seconds) * 1000)
        let st: Schemas.PlaybackProgress.StatePayload = state == "playing" ? .playing : .paused
        Task { _ = try? await client.reportPlayback(path: .init(sessionId: s.session), body: .json(.init(positionMs: pos, state: st))) }
    }

    // MARK: - Carrying on after the app closes

    /// What's saved on the device: the queue and what it came from, for one person on one server.
    private struct SavedMusic: Codable, Sendable {
        var owner: String
        var queue: PlayQueue.Saved
        var sourceTitle: String?
        var sourceRadio: RadioRequest?
        var sourceContext: String?
        var sourceStation: Bool
    }

    /// Who the saved music belongs to: the server and the person signed in.
    private var saveOwner: String? {
        // The server itself, not the address it was reached at: saved at home, the music is
        // still theirs when the app next connects from outside (another address).
        guard let server = app.server?.id, let me = app.me?.id else { return nil }
        return "\(server)|\(me)"
    }

    private static var savedQueueFile: URL {
        #if os(tvOS)
        // The TV has no lasting storage of its own for apps; its caches usually stay.
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        return dir.appendingPathComponent("music-queue.json")
    }

    private static let positionKey = "marquee.musicPosition"
    /// Whose saved queue was closed and must not come back (cleared by the next queue saved).
    private static let closedKey = "marquee.musicClosed"

    /// Saves the queue a moment after it changes (several changes at once save once).
    private func scheduleSave() {
        guard queue.current != nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.saveQueueNow()
        }
    }

    /// The queue to the device (written off the main thread). An empty queue isn't saved: it
    /// was stopped by signing out or switching profile, and the person's music waits for them.
    private func saveQueueNow() {
        guard let owner = saveOwner, queue.current != nil else { return }
        UserDefaults.standard.removeObject(forKey: Self.closedKey)
        let saved = SavedMusic(owner: owner, queue: queue.saved, sourceTitle: source?.title, sourceRadio: source?.radio,
                               sourceContext: source?.context, sourceStation: source?.isStation ?? false)
        let file = Self.savedQueueFile
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(saved) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        savePosition()
    }

    /// Where in the current track it is (small, so it's saved often).
    private func savePosition() {
        guard let owner = saveOwner, let entry = queue.current, remote == nil else { return }
        lastPositionSave = Date()
        let at = resumeAt ?? time
        UserDefaults.standard.set(["owner": owner, "item": entry.item.id, "index": queue.index, "time": at] as [String: Any],
                                  forKey: Self.positionKey)
    }

    /// Puts back the music that was playing or paused when the app last closed, paused where
    /// it stopped, so play carries on from there. Nothing happens when something is already in
    /// the queue, or the saved music is someone else's.
    public func restoreSavedQueue() {
        guard queue.current == nil, remote == nil, let owner = saveOwner,
              UserDefaults.standard.string(forKey: Self.closedKey) != owner else { return }
        let file = Self.savedQueueFile
        Task {
            let saved: SavedMusic? = await Task.detached(priority: .userInitiated) {
                guard let data = try? Data(contentsOf: file) else { return nil }
                return try? JSONDecoder().decode(SavedMusic.self, from: data)
            }.value
            guard let saved, saved.owner == owner, saveOwner == owner, queue.current == nil, remote == nil else { return }
            var restored = PlayQueue(saved: saved.queue)
            var at = 0.0
            if let pos = UserDefaults.standard.dictionary(forKey: Self.positionKey), pos["owner"] as? String == owner {
                let index = pos["index"] as? Int ?? restored.index
                let item = (pos["item"] as? NSNumber)?.int64Value
                if restored.entries.indices.contains(index), item == nil || restored.entries[index].item.id == item {
                    restored.setIndex(index)
                    at = pos["time"] as? Double ?? 0
                }
            }
            guard let entry = restored.current else { return }
            newSource(saved.sourceTitle.map {
                Source(title: $0, radio: saved.sourceRadio, context: saved.sourceContext, generated: saved.sourceStation)
            })
            queue = restored
            let length = Double(entry.item.durationMs ?? 0) / 1000
            // Within the last few seconds: the next play starts the track again.
            if length > 0, at > length - 5 { at = 0 }
            resumeAt = at
            time = at
            duration = length
            playing = false
            userPaused = true
            updateNowPlaying()
        }
    }

    // MARK: - System integration

    private func activateAudioSession() {
        #if os(iOS)
        // Long-form audio: AirPlay 2 speakers (HomePod, Sonos and other AirPlay 2 speakers,
        // including several at once) are offered as routes for music, as in Apple Music.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? AVAudioSession.sharedInstance().setActive(true)
        #elseif os(tvOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.mediaCommand(.play) }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.mediaCommand(.pause) }; return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.mediaCommand(.toggle) }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.mediaCommand(.next) }; return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.mediaCommand(.previous) }; return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.mediaCommand(.seek(e.positionTime)) }
            return .success
        }
    }

    /// A media key, Control Center or the lock screen.
    private func mediaCommand(_ command: MediaCommand) {
        if mediaCommandOverride?(command) == true { return }
        switch command {
        case .play: resume()
        case .pause: pause()
        case .toggle: toggle()
        case .next: next()
        case .previous: previous()
        case .seek(let at): seek(at)
        }
    }

    private func updateNowPlaying() {
        if nowPlayingBorrowed { return }
        guard let t = queue.current?.item else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            #if os(macOS)
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            #endif
            return
        }
        // The lock screen runs its clock from the rate: 1 only while audio actually plays here,
        // so a track waiting for data doesn't look like it's playing silently.
        var elapsed = time
        var rate = playing ? 1.0 : 0.0
        if remote == nil, player.currentItem != nil {
            let t = player.currentTime().seconds
            if t.isFinite { elapsed = max(0, t) }
            rate = player.timeControlStatus == .playing ? 1 : 0
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artistCredit ?? t.grandparentTitle ?? "",
            MPMediaItemPropertyAlbumTitle: t.parentTitle ?? "",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        // Artwork belongs to an item id; it's fetched once per track, not restarted on every update.
        if artworkItem == t.id, let artwork {
            info[MPMediaItemPropertyArtwork] = artwork
        } else if artworkLoading != t.id {
            loadArtwork(for: t)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        #if os(macOS)
        // On the Mac, Control Center and the media keys go by this, not the rate.
        MPNowPlayingInfoCenter.default().playbackState = playing ? .playing : .paused
        #endif
    }

    private func loadArtwork(for t: Item) {
        artworkTask?.cancel()
        artworkLoading = t.id
        artworkItem = nil
        artwork = nil
        // Offline: the picture kept with the download, if there is one.
        let local = app.isOffline ? downloads?.posterURL(t.id) : nil
        guard let url = local ?? app.imageURL(t.images?.poster, pixels: 600) else { return }
        let id = t.id
        artworkTask = Task { [weak self] in
            // A failed fetch isn't retried for this track (updates come every second while casting).
            guard let (data, _) = try? await URLSession.shared.data(from: url), !Task.isCancelled else { return }
            #if canImport(UIKit)
            // Decoded off the main thread.
            let image = await Task.detached(priority: .utility) { () -> UIImage? in
                guard let image = UIImage(data: data) else { return nil }
                return image.preparingForDisplay() ?? image
            }.value
            guard let self, let image, !Task.isCancelled, self.artworkLoading == id else { return }
            let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.artwork = art
            self.artworkItem = id
            guard self.queue.current?.item.id == id else { return }
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            info[MPMediaItemPropertyArtwork] = art
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            #elseif canImport(AppKit)
            guard let self, !Task.isCancelled, self.artworkLoading == id, let image = NSImage(data: data) else { return }
            let art = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.artwork = art
            self.artworkItem = id
            guard self.queue.current?.item.id == id, !self.nowPlayingBorrowed else { return }
            var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            info[MPMediaItemPropertyArtwork] = art
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            #endif
        }
    }
}

// MARK: - The Mac and Sonos rooms

extension MusicPlayer: SpeakerMusicHost {
    public var speakerQueue: (items: [Int64], index: Int) { (queue.entries.map(\.item.id), queue.index) }
    public var speakerTime: Double { time }
    public var speakerContext: String? { queue.current?.playContext }
    public var speakerWaitsForMore: Bool { source?.radio != nil }

    public func stopWaitingForMore() {
        radioRetry?.cancel()
        radioRanOut = false
        refillGeneration += 1 // a top-up on its way would start it here, out of the blue
        refilling = false
        remoteQueueEnded = true
    }

    public func attachSpeaker(_ remote: any RemoteQueuePlayback) {
        self.remote = remote
    }

    public func detachSpeaker() { remote = nil }

    /// A room playing the queue itself moved on: the queue follows, and a radio tops up. Nothing
    /// is sent back to the room for it.
    public func remoteMoved(toQueueIndex index: Int) {
        guard remote != nil, queue.entries.indices.contains(index), index != queue.index else { return }
        noteFinishedIfMovedOn(to: index)
        queue.setIndex(index)
        time = 0
        duration = Double(queue.current?.item.durationMs ?? 0) / 1000
        retriedEntry = nil
        updateNowPlaying()
        topUpRadio()
    }

    private func noteFinishedIfMovedOn(to index: Int) {
        if index > queue.index { noteFinished(queue.current) }
    }
}

/// A media key, Control Center or the lock screen asking for something.
public enum MediaCommand: Sendable {
    case play, pause, toggle, next, previous
    case seek(Double)
}

/// A device that holds the queue itself and moves through it on its own (a Sonos room), rather
/// than being sent one track at a time.
@MainActor
public protocol RemoteQueuePlayback: RemotePlayback {
    /// Moves on in the device's queue; false when it can't, and the player then sends it the queue
    /// again from where it should be.
    func skip(forward: Bool) -> Bool
    /// The queue here changed (a radio's top-up, Play Next, a move, shuffle).
    func queueChanged()
    /// Everything stopped (signed out, say). The task finishes when the device has been told.
    @discardableResult func queueStopped() -> Task<Void, Never>?
}

/// Another device playing the queue (Chromecast, D82), driven by MusicPlayer.
@MainActor
public protocol RemotePlayback: AnyObject {
    /// `context`: what the play was started from, for the server's statistics (MUSIC-17).
    func play(_ item: Item, at seconds: Double, context: String?)
    func toggle()
    func resume()
    func pause()
    func seek(_ seconds: Double)
}
