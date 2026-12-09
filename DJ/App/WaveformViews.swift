import DJEngine
import SwiftUI

/// Where the playhead is for each frame drawn, so the waveform scrolls evenly at the display's
/// rate. The deck's position is only updated once per audio callback, and the frames don't
/// line up with the callbacks, so the position is carried forward on the audio clock (the
/// engine's sample clock against the host clock) and the shown playhead follows it gently:
/// it moves on at the deck's rate each frame and eases out any small difference, never
/// stepping back; a seek, a loop or a jump of more than 0.15 s is followed at once.
@MainActor
final class PlayheadClock {
    private var shown = -1.0
    private var lastFrame = Date.distantPast

    func position(_ deck: Deck, engine: MixEngine, now: Date) -> Double {
        let p = deck.position.value
        let dt = now.timeIntervalSince(lastFrame)
        lastFrame = now
        guard deck.isPlaying.value != 0 else { shown = p; return p }
        let rate = deck.rate.value
        let since = (engine.engineTimeNow() - Double(deck.stamp.value)) / engine.sampleRate
        let target = p + min(0.25, max(-0.05, since)) * rate
        let predicted = shown + min(0.1, max(0, dt)) * rate
        let error = target - predicted
        if shown < 0 || abs(error) > 0.15 {
            shown = target
        } else {
            // Catch up a little faster than fall back, and never move against the play direction.
            let next = predicted + (error > 0 ? error * 0.12 : error * 0.06)
            shown = rate >= 0 ? max(shown, next) : min(shown, next)
        }
        return shown
    }
}

/// One deck's waveform zoomed around the playhead (the playhead in the middle).
struct ZoomedWaveform: View {
    let deck: DeckModel
    @Environment(AppModel.self) private var app
    @Environment(\.displayScale) private var scale
    @State private var clock = PlayheadClock()
    @State private var dragStart: Double?

    var body: some View {
        let colour = Theme.deck(deck.index)
        TimelineView(.animation(paused: !deck.playing)) { tl in
            Canvas(rendersAsynchronously: false) { ctx, size in
                let pos = clock.position(deck.deck, engine: app.engine, now: tl.date)
                draw(ctx: &ctx, size: size, pos: pos)
            }
        }
        .background(Color.black)
        .overlay(alignment: .topLeading) {
            if deck.state != .ready {
                stateLabel.padding(6)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(colour.opacity(deck.playing ? 0.9 : 0.35), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 2).onChanged { g in
            guard deck.isReady else { return }
            if deck.playing {
                deck.nudge(Double(g.translation.width - (dragStart ?? 0)) / 20)
                dragStart = g.translation.width
            } else {
                if dragStart == nil { dragStart = deck.position }
                let secondsPerPoint = app.waveformZoom / 800
                deck.seek((dragStart ?? 0) - Double(g.translation.width) * secondsPerPoint)
            }
        }.onEnded { _ in dragStart = nil })
        .dropDestination(for: String.self) { items, _ in app.dropTrack(items, on: deck) }
        .accessibilityLabel("Deck \(deck.name) waveform")
    }

    @ViewBuilder private var stateLabel: some View {
        switch deck.state {
        case .empty: Text("Drop a track here").foregroundStyle(Theme.muted)
        case let .downloading(p): Label("Downloading \(Int(p * 100))%", systemImage: "arrow.down.circle").foregroundStyle(Theme.muted)
        case .decoding: Label("Preparing", systemImage: "waveform").foregroundStyle(Theme.muted)
        case let .failed(e): Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.red)
        case .ready: EmptyView()
        }
    }

    /// A thin line's x on the screen's pixel grid, so it stays crisp.
    private func snap(_ x: CGFloat) -> CGFloat { (x * scale).rounded() / scale }

    private func draw(ctx: inout GraphicsContext, size: CGSize, pos: Double) {
        let span = app.waveformZoom
        let t0 = pos - span / 2
        let w = size.width, h = size.height
        let x = { (t: Double) -> CGFloat in CGFloat((t - t0) / span) * w }
        let a = deck.analysis
        let mid = h / 2 + 7
        let amp = (h - 16) / 2
        // Section bands along the top.
        for s in a.sections where s.end > t0 && s.start < t0 + span {
            let r = CGRect(x: x(s.start), y: 0, width: x(s.end) - x(s.start), height: 12)
            ctx.fill(Path(r), with: .color(Theme.section(s.kind.rawValue).opacity(0.35)))
            if r.width > 40 {
                ctx.draw(Text(s.kind.rawValue.capitalized).font(.system(size: 9, weight: .semibold)).foregroundColor(.white.opacity(0.85)),
                         at: CGPoint(x: max(r.minX + 4, 4), y: 6), anchor: .leading)
            }
        }
        // Loop region.
        if let l = deck.deck.loop {
            ctx.fill(Path(CGRect(x: x(l.lowerBound), y: 12, width: x(l.upperBound) - x(l.lowerBound), height: h - 12)),
                     with: .color(Color.green.opacity(0.14)))
        }
        // Beat, bar and phrase lines.
        if let g = a.grid {
            let b0 = g.beat(at: t0).rounded(.up), b1 = g.beat(at: t0 + span)
            if b1 > b0 {
                var b = b0
                while b <= b1 {
                    let rel = b - g.downbeatIndex
                    let barStart = rel.truncatingRemainder(dividingBy: Double(g.beatsPerBar)) == 0
                    let phrase = rel.truncatingRemainder(dividingBy: Double(g.beatsPerBar * 8)) == 0
                    let xx = snap(x(g.time(ofBeat: b)))
                    let op = phrase ? 0.55 : (barStart ? 0.28 : 0.1)
                    ctx.fill(Path(CGRect(x: xx, y: 12, width: phrase ? 1.5 : 1, height: h - 12)), with: .color(.white.opacity(op)))
                    b += 1
                }
            }
        }
        // The waveform: three bands, largest first, as smooth outlines. Columns sit on a grid
        // fixed to the track's time, not to the screen, so the shape scrolls with the music
        // instead of being picked afresh (and shimmering) every frame.
        if let wf = deck.waveform, wf.count > 0 {
            let cols = deck.app.waveformStyle.colours
            let env = WaveEnvelope(wf, from: t0, span: span, width: w)
            let fill = { (c: Color) -> GraphicsContext.Shading in
                .linearGradient(Gradient(stops: [.init(color: c.opacity(0.7), location: 0), .init(color: c, location: 0.5),
                                                 .init(color: c.opacity(0.7), location: 1)]),
                                startPoint: CGPoint(x: 0, y: mid - amp), endPoint: CGPoint(x: 0, y: mid + amp))
            }
            ctx.fill(env.path(\.low, mid: mid, amp: amp), with: fill(cols.low))
            ctx.fill(env.path(\.mid, mid: mid, amp: amp * 0.7), with: fill(cols.mid))
            ctx.fill(env.path(\.high, mid: mid, amp: amp * 0.42), with: fill(cols.high))
            ctx.fill(Path(CGRect(x: 0, y: mid - 0.25, width: w, height: 0.5)), with: .color(.white.opacity(0.18)))
            ctx.fill(Path(CGRect(x: 0, y: 12, width: w / 2, height: h - 12)), with: .color(.black.opacity(0.3)))
        }
        // Cue point, hot cues.
        if deck.isReady {
            let cx = x(deck.cuePoint)
            var tri = Path()
            tri.move(to: CGPoint(x: cx - 5, y: 12)); tri.addLine(to: CGPoint(x: cx + 5, y: 12)); tri.addLine(to: CGPoint(x: cx, y: 19)); tri.closeSubpath()
            ctx.fill(tri, with: .color(.white))
        }
        for (slot, p) in deck.pads where p.seconds > t0 && p.seconds < t0 + span {
            let c = Theme.pads[(slot - 1) % 8]
            let xx = x(p.seconds)
            ctx.fill(Path(CGRect(x: xx, y: 12, width: 1.5, height: h - 12)), with: .color(c))
            ctx.fill(Path(roundedRect: CGRect(x: xx + 1, y: h - 14, width: 11, height: 12), cornerRadius: 2), with: .color(c))
            ctx.draw(Text("\(slot)").font(.system(size: 9, weight: .bold)).foregroundColor(.black), at: CGPoint(x: xx + 6.5, y: h - 8))
        }
        // AI: suggested mix points and the planned transition, in gold.
        if app.aiMode != .off {
            let marks: [(String, Double)] = [("IN", a.cuePoints["mix_in"]), ("OUT", deck.exitPoint)].compactMap { k, t in t.map { (k, $0) } }
            for (label, t) in marks where t > t0 && t < t0 + span {
                let xx = x(t)
                ctx.fill(Path(CGRect(x: xx - 1, y: 12, width: 2, height: h - 12)), with: .color(Theme.gold.opacity(0.8)))
                ctx.draw(Text(label).font(.system(size: 8, weight: .heavy)).foregroundColor(Theme.gold),
                         at: CGPoint(x: xx + 3, y: 20), anchor: .leading)
            }
            if let p = app.autopilot.plan, app.autopilot.planStart != nil,
               deck.index == app.autopilot.planFrom || deck.index == app.autopilot.planTo {
                let outgoing = deck.index == app.autopilot.planFrom
                let start = outgoing ? p.outStart : p.inStart
                let len = p.length * (outgoing ? deck.deck.rate.value : p.incomingRate)
                if start + len > t0 && start < t0 + span {
                    ctx.fill(Path(CGRect(x: x(start), y: 12, width: x(start + len) - x(start), height: h - 12)), with: .color(Theme.gold.opacity(0.10)))
                }
            }
        }
        // The playhead, with a soft shadow so it reads over loud passages.
        let ph = snap(w / 2)
        ctx.fill(Path(CGRect(x: ph - 2, y: 0, width: 4, height: h)), with: .color(.black.opacity(0.35)))
        ctx.fill(Path(CGRect(x: ph - 1, y: 0, width: 2, height: h)), with: .color(.white))
    }
}

/// The whole track, thin: sections, the played part dimmed, the next mix point in gold.
struct OverviewWaveform: View {
    let deck: DeckModel
    @Environment(AppModel.self) private var app

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let dur = max(1, deck.duration)
            for s in deck.analysis.sections {
                ctx.fill(Path(CGRect(x: CGFloat(s.start / dur) * w, y: 0, width: CGFloat((s.end - s.start) / dur) * w, height: 3)),
                         with: .color(Theme.section(s.kind.rawValue).opacity(0.8)))
            }
            if let o = deck.overview, o.count > 0 {
                let cols = app.waveformStyle.colours
                let env = WaveEnvelope(o, from: 0, span: Double(o.count) / Waveform.binsPerSecond, width: w)
                let mid = h / 2 + 1.5, amp = (h - 4) / 2
                ctx.fill(env.path(\.loud, mid: mid, amp: amp), with: .color(cols.low.opacity(0.85)))
                ctx.fill(env.path(\.high, mid: mid, amp: amp * 0.42), with: .color(cols.high.opacity(0.7)))
            }
            guard deck.hasTrack, deck.duration > 0 else { return }
            let px = CGFloat(deck.position / dur) * w
            ctx.fill(Path(CGRect(x: 0, y: 0, width: px, height: h)), with: .color(.black.opacity(0.45)))
            // The last 30 seconds in red.
            let tail = CGFloat(max(0, dur - 30) / dur) * w
            ctx.fill(Path(CGRect(x: tail, y: h - 2, width: w - tail, height: 2)), with: .color(Theme.red.opacity(0.8)))
            if app.aiMode != .off, let t = deck.exitPoint, t > deck.position {
                ctx.fill(Path(CGRect(x: CGFloat(t / dur) * w - 1, y: 0, width: 2, height: h)), with: .color(Theme.gold))
            }
            ctx.fill(Path(CGRect(x: px - 1, y: 0, width: 2, height: h)), with: .color(Theme.deck(deck.index)))
        }
        .background(Color.black.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture().onEnded { e in
            guard deck.isReady else { return }
            deck.seek(Double(e.location.x / max(1, overviewWidth)) * deck.duration)
        })
        .background(GeometryReader { g in Color.clear.onAppear { overviewWidth = g.size.width }.onChange(of: g.size.width) { _, v in overviewWidth = v } })
        .accessibilityLabel("Deck \(deck.name) overview")
        .help("Click to jump")
    }

    @State private var overviewWidth: CGFloat = 1
}

/// A waveform resampled to one column per point across a view, each column on a grid fixed to
/// the track's time: a column covering several bins takes their peak, and one narrower than a
/// bin is interpolated between its neighbours, so close zooms stay smooth.
struct WaveEnvelope {
    struct Column { var x: CGFloat; var low, mid, high: CGFloat; var loud: CGFloat { max(low, mid) } }
    var columns: [Column] = []

    init(_ wf: Waveform, from t0: Double, span: Double, width: CGFloat) {
        guard span > 0, width > 0, wf.count > 0 else { return }
        let perSecond = Double(width) / span            // columns (points) a second
        let bins = Waveform.binsPerSecond
        let c0 = Int((t0 * perSecond).rounded(.down)) - 1
        let c1 = Int(((t0 + span) * perSecond).rounded(.up)) + 1
        columns.reserveCapacity(c1 - c0 + 1)
        let n = wf.count
        func peak(_ v: [Float], _ a: Int, _ b: Int) -> Float {
            var m: Float = 0
            var i = max(0, a)
            while i < min(n, b) { m = max(m, v[i]); i += 1 }
            return m
        }
        func lerp(_ v: [Float], _ at: Double) -> Float {
            let i = Int(at.rounded(.down)), f = Float(at - Double(i))
            let a = i >= 0 && i < n ? v[i] : 0, b = i + 1 >= 0 && i + 1 < n ? v[i + 1] : 0
            return a + (b - a) * f
        }
        for c in c0...c1 {
            let ta = Double(c) / perSecond, tb = Double(c + 1) / perSecond
            let ba = ta * bins, bb = tb * bins
            guard bb >= 0, ba < Double(n) else { continue }
            let l, m, h: Float
            if bb - ba >= 1 {
                let a = Int(ba.rounded(.down)), b = Int(bb.rounded(.up))
                l = peak(wf.low, a, b); m = peak(wf.mid, a, b); h = peak(wf.high, a, b)
            } else {
                let at = (ba + bb) / 2 - 0.5
                l = lerp(wf.low, at); m = lerp(wf.mid, at); h = lerp(wf.high, at)
            }
            let x = CGFloat(((ta + tb) / 2 - t0) / span) * width
            columns.append(Column(x: x, low: CGFloat(l), mid: CGFloat(m), high: CGFloat(h)))
        }
    }

    /// The band as a closed outline, mirrored about `mid`.
    func path(_ band: KeyPath<Column, CGFloat>, mid: CGFloat, amp: CGFloat) -> Path {
        var p = Path()
        guard let first = columns.first, let last = columns.last else { return p }
        p.move(to: CGPoint(x: first.x, y: mid))
        for c in columns { p.addLine(to: CGPoint(x: c.x, y: mid - amp * c[keyPath: band])) }
        p.addLine(to: CGPoint(x: last.x, y: mid))
        for c in columns.reversed() { p.addLine(to: CGPoint(x: c.x, y: mid + amp * c[keyPath: band])) }
        p.closeSubpath()
        return p
    }
}
