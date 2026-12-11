import Foundation

/// A deck as it will be for a transition heard ahead (DJ-11): its track, stems, tempo, key shift
/// and stem levels.
public struct PreviewDeck: Sendable {
    public var audio: TrackAudio
    public var stems: StemAudio?
    public var rate: Double
    public var keyShift: Int
    public var stemLevels: [Double]

    public init(audio: TrackAudio, stems: StemAudio?, rate: Double, keyShift: Int, stemLevels: [Double] = [1, 1, 1, 1]) {
        self.audio = audio
        self.stems = stems
        self.rate = rate
        self.keyShift = keyShift
        self.stemLevels = stemLevels
    }
}

public extension MixEngine {
    /// A transition rendered ahead, as it will sound (DJ-11): from `preroll` seconds before it
    /// starts to `postroll` after it ends, with the outgoing track playing into it, rendered on
    /// a mix of its own, off the audio thread.
    static func renderTransition(_ plan: TransitionPlan, from out: PreviewDeck, to incoming: PreviewDeck, sampleRate: Double,
                                 preroll: Double = 4, postroll: Double = 4) -> TrackAudio {
        let e = MixEngine(decks: 2, sampleRate: sampleRate)
        e.crossfader.value = 0
        for (i, d) in [out, incoming].enumerated() {
            for (s, v) in d.stemLevels.enumerated() where s < 4 { e.channels[i].stems[s].value = v }
        }
        let a = e.decks[0], b = e.decks[1]
        a.load(out.audio, at: max(0, plan.outStart - preroll * out.rate))
        a.setRate(out.rate)
        a.setKeyLock(true)
        a.setKeyShift(out.keyShift)
        if let s = out.stems { a.setStems(s, for: out.audio) }
        a.play()
        b.load(incoming.audio, at: plan.inStart)
        b.setKeyShift(incoming.keyShift)
        if let s = incoming.stems { b.setStems(s, for: incoming.audio) }
        e.channels[1].volume.value = 0
        e.perform(plan, from: 0, to: 1)
        // The outgoing deck stops when the transition ends; render on a little past it.
        let total = Int((min(preroll, plan.outStart / max(0.01, out.rate)) + plan.span + postroll) * sampleRate)
        var left: [Float] = [], right: [Float] = []
        left.reserveCapacity(total); right.reserveCapacity(total)
        var done = 0
        while done < total {
            let n = min(8192, total - done)
            let block = e.renderForTesting(n)
            left += block.left
            right += block.right
            done += n
        }
        return TrackAudio(left: left, right: right, sampleRate: sampleRate)
    }
}
