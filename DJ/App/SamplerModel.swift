import AppKit
import DJEngine
import Foundation
import Observation
import UniformTypeIdentifiers

/// The sampler's eight pads as the interface sees them (DJ-5): each empty or one of the
/// person's own sound files (copied into the app's folder), kept on this Mac.
@MainActor @Observable
final class SamplerModel {
    struct Slot: Codable, Equatable {
        var name: String
        /// The file in the samples folder.
        var file: String
    }

    @ObservationIgnored unowned let app: AppModel
    private(set) var slots: [Slot?]
    /// Which pads are playing: bit `pad`.
    private(set) var active: Int64 = 0
    var level: Double = UserDefaults.standard.object(forKey: "sampler.level") as? Double ?? 0.8 {
        didSet {
            app.engine.sampler.level.value = level
            UserDefaults.standard.set(level, forKey: "sampler.level")
        }
    }

    /// Where the person's sounds are kept.
    private var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "app.marquee.DJ/Samples")
    }

    init(app: AppModel) {
        self.app = app
        if let data = UserDefaults.standard.data(forKey: "sampler.slots"), let s = try? JSONDecoder().decode([Slot?].self, from: data),
           s.count == Sampler.pads {
            slots = s
        } else {
            slots = Array(repeating: nil, count: Sampler.pads)
        }
        app.engine.sampler.level.value = level
        for p in 0..<Sampler.pads { prepare(p) }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(slots) { UserDefaults.standard.set(data, forKey: "sampler.slots") }
    }

    /// Makes or decodes a pad's sound, off the main thread, and puts it on the pad.
    private func prepare(_ pad: Int) {
        let sampler = app.engine.sampler
        let sr = app.engine.sampleRate
        guard let slot = slots[pad] else { sampler.load(nil, pad: pad); return }
        let url = folder.appending(path: slot.file)
        Task.detached(priority: .utility) {
            let audio = try? TrackAudio.decode(url: url, sampleRate: sr)
            await MainActor.run {
                // Still the sound on that pad.
                guard self.slots[pad] == slot else { return }
                sampler.load(audio, pad: pad)
                if audio == nil { self.app.message("Sampler: \(slot.name) couldn't be read.") }
            }
        }
    }

    func tick() {
        let a = app.engine.sampler.active.value
        if a != active { active = a }
    }

    func isPlaying(_ pad: Int) -> Bool { active & (1 << pad) != 0 }

    /// Plays a pad: on the next beat of `deck` (or of the deck playing) when quantise is on.
    func play(_ pad: Int, from deck: DeckModel? = nil) {
        guard slots[pad] != nil else { return }
        let e = app.engine
        let d = (deck?.playing == true ? deck : nil) ?? app.decks.first { $0.playing && $0.volume > 0.05 }
        guard app.quantize, let d, let g = d.analysis.grid else { e.sampler.trigger(pad); return }
        let now = e.sampleTime.value
        let pos = e.position(of: d.index, atSample: now)
        let next = g.time(ofBeat: g.beat(at: pos + 0.01).rounded(.up))
        let wait = (next - pos) / max(0.01, d.deck.rate.value)
        // Within a few milliseconds of a beat: now.
        e.sampler.trigger(pad, atSample: wait < 0.01 ? nil : now + Int64(wait * e.sampleRate))
    }

    func stop(_ pad: Int) { app.engine.sampler.stop(pad) }

    func clear(_ pad: Int) {
        removeFile(of: pad)
        slots[pad] = nil
        save()
        prepare(pad)
    }

    /// Asks for a sound file and puts it on a pad (a copy is kept in the app's folder).
    func chooseFile(_ pad: Int) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "Choose a sound for pad \(pad + 1)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(url, pad: pad)
    }

    /// A pad's copy of its file, unless another pad still uses it.
    private func removeFile(of pad: Int) {
        guard let old = slots[pad]?.file, !slots.enumerated().contains(where: { $0.offset != pad && $0.element?.file == old }) else { return }
        try? FileManager.default.removeItem(at: folder.appending(path: old))
    }

    func load(_ url: URL, pad: Int) {
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString).\(url.pathExtension)"
        do {
            try fm.copyItem(at: url, to: folder.appending(path: name))
        } catch {
            app.message("Sampler: \(error.localizedDescription)")
            return
        }
        removeFile(of: pad)
        slots[pad] = Slot(name: url.deletingPathExtension().lastPathComponent, file: name)
        save()
        prepare(pad)
    }
}
