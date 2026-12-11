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
    /// The performance layout's look: stronger grid lines, a wider playhead, larger labels.
    var highContrast = false
    /// Seconds across the view (nil: the app's waveform zoom).
    var zoom: Double?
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
                let secondsPerPoint = (zoom ?? app.waveformZoom) / 800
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
        let span = zoom ?? app.waveformZoom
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
                ctx.draw(Text(s.kind.rawValue.capitalized).font(.system(size: highContrast ? 11 : 9, weight: .semibold)).foregroundColor(.white.opacity(highContrast ? 1 : 0.85)),
                         at: CGPoint(x: max(r.minX + 4, 4), y: 6), anchor: .leading)
            }
        }
        // Loop region.
        if let l = deck.deck.loop {
            ctx.fill(Path(CGRect(x: x(l.lowerBound), y: 12, width: x(l.upperBound) - x(l.lowerBound), height: h - 12)),
                     with: .color(Color.green.opacity(0.14)))
        }
        // Slip: where the track is underneath while it's held.
        let slip = deck.deck.slipPosition.value
        if slip >= 0, slip > t0, slip < t0 + span {
            ctx.fill(Path(CGRect(x: x(slip) - 1, y: 12, width: 2, height: h - 12)), with: .color(Color.orange.opacity(0.8)))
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
                    let op = highContrast ? (phrase ? 0.9 : (barStart ? 0.5 : 0.2)) : (phrase ? 0.55 : (barStart ? 0.28 : 0.1))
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
            ctx.fill(Path(CGRect(x: 0, y: 12, width: w / 2, height: h - 12)), with: .color(.black.opacity(highContrast ? 0.45 : 0.3)))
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
            if let plan = PlanOnDeck.on(deck, app: app) {
                plan.draw(in: &ctx, x: x, from: t0, span: span, height: h, position: pos, grid: a.grid)
            }
        }
        // The playhead, with a soft shadow so it reads over loud passages.
        let ph = snap(w / 2)
        let pw: CGFloat = highContrast ? 3 : 2
        ctx.fill(Path(CGRect(x: ph - pw, y: 0, width: pw * 2, height: h)), with: .color(.black.opacity(0.35)))
        ctx.fill(Path(CGRect(x: ph - pw / 2, y: 0, width: pw, height: h)), with: .color(.white))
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
            if app.aiMode != .off, let plan = PlanOnDeck.on(deck, app: app) {
                // Autopilot's transition: where it runs on the whole track.
                let x0 = CGFloat(plan.start / dur) * w, x1 = CGFloat((plan.start + plan.length) / dur) * w
                ctx.fill(Path(CGRect(x: x0, y: 0, width: max(2, x1 - x0), height: h)), with: .color(Theme.gold.opacity(plan.scheduled ? 0.35 : 0.2)))
                ctx.fill(Path(CGRect(x: x0 - 1, y: 0, width: 2, height: h)), with: .color(Theme.gold))
            } else if app.aiMode != .off, let t = deck.exitPoint, t > deck.position {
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

/// Autopilot's transition as one deck sees it (DJ-9, DJ-11): where on the track it runs, what
/// it does, and how the fader, the bass and the filter move, drawn over the waveform in gold. A
/// scheduled transition is solid; one suggested in guide mode (for you to mix) is dashed.
struct PlanOnDeck {
    let plan: TransitionPlan
    let outgoing: Bool
    let scheduled: Bool
    /// Where it starts on this track (seconds), and how fast the track moves while it runs.
    let start: Double
    let rate: Double
    let lanes: [Control: [(Double, Double)]]
    let deck: Int

    var length: Double { plan.span * rate }

    @MainActor static func on(_ d: DeckModel, app: AppModel) -> PlanOnDeck? {
        guard let ap = app.autopilot as Autopilot? else { return nil }
        let p: TransitionPlan, from: Int, to: Int, scheduled: Bool
        if let i = ap.interlude, d.index == i.from || d.index == i.deck {
            (p, from, to, scheduled) = (i.plan, i.from, i.deck, true)
        } else if let sp = ap.plan, ap.planStart != nil {
            (p, from, to, scheduled) = (sp, ap.planFrom, ap.planTo, true)
        } else if let s = ap.suggested {
            (p, from, to, scheduled) = (s.plan, s.from, s.to, false)
        } else {
            return nil
        }
        guard d.index == from || d.index == to, d.hasTrack else { return nil }
        let outgoing = d.index == from
        return PlanOnDeck(plan: p, outgoing: outgoing, scheduled: scheduled,
                          start: outgoing ? p.outStart : p.inStart,
                          rate: outgoing ? d.deck.rate.value : p.incomingRate,
                          lanes: p.lanes(a: from, b: to), deck: d.index)
    }

    /// What it does, for the label: "Bass swap · Echo out · 16 bars", or "In · 16 bars".
    var label: String {
        let moves = TransitionPlan.Move.allCases.filter { plan.moves.contains($0) }.map(\.name)
        let what = plan.moves.contains(.interlude) ? (outgoing ? "Mashup: vocals over this" : "Mashup: vocals")
            : plan.moves.contains(.mashupIn) || plan.moves.contains(.mashupOut) ? (outgoing ? "Mashup out" : "Mashup in")
            : outgoing ? (moves.isEmpty ? "Mix out" : moves.joined(separator: " · ")) : "Mix in"
        return (scheduled ? "" : "Suggested: ") + what + " · \(plan.bars) bars"
    }

    func draw(in ctx: inout GraphicsContext, x: (Double) -> CGFloat, from t0: Double, span: Double, height h: CGFloat,
              position: Double, grid: BeatGrid?) {
        let end = start + length
        guard end > t0, start < t0 + span else { return }
        let gold = Theme.gold
        let x0 = x(start), x1 = x(end)
        let top: CGFloat = 12
        let dash: [CGFloat] = scheduled ? [] : [5, 3]
        ctx.fill(Path(CGRect(x: x0, y: top, width: x1 - x0, height: h - top)), with: .color(gold.opacity(scheduled ? 0.12 : 0.07)))
        var frame = Path()
        frame.addRect(CGRect(x: x0, y: top + 0.5, width: x1 - x0, height: h - top - 1))
        ctx.stroke(frame, with: .color(gold.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: dash))
        // What it does, at its start; before it starts, how many bars away.
        var head = label
        if position < start, let g = grid {
            let bars = Int((g.bar(at: start) - g.bar(at: position)).rounded(.up))
            if bars > 0 { head += " · in \(bars) bar\(bars == 1 ? "" : "s")" }
        }
        ctx.draw(Text(head).font(.system(size: 9, weight: .bold)).foregroundColor(gold),
                 at: CGPoint(x: max(x0, 0) + 4, y: top + 9), anchor: .leading)
        // The moves: fader solid, bass dashed, filter dotted; each as how much of it you hear.
        let y0 = top + 18, y1 = h - 5
        let curves: [(Control, String, [CGFloat], (Double) -> Double)] = [
            (.volume(deck), "FADER", [], { $0 }),
            (.low(deck), "BASS", [4, 3], { $0 >= 0 ? 1 : 1 + $0 }),
            (.filter(deck), "FILTER", [1, 3], { 1 - min(1, abs($0)) }),
        ]
        for (control, name, style, level) in curves {
            guard let pts = lanes[control], pts.count > 1 else { continue }
            var path = Path()
            for (i, (t, v)) in pts.enumerated() {
                let p = CGPoint(x: x(start + t * rate), y: y1 - CGFloat(level(v)) * (y1 - y0))
                i == 0 ? path.move(to: p) : path.addLine(to: p)
            }
            ctx.stroke(path, with: .color(gold.opacity(0.9)), style: StrokeStyle(lineWidth: 1.5, dash: style))
            if let last = pts.last {
                let lx = x(start + last.0 * rate), ly = y1 - CGFloat(level(last.1)) * (y1 - y0)
                ctx.draw(Text(name).font(.system(size: 7, weight: .heavy)).foregroundColor(gold.opacity(0.9)),
                         at: CGPoint(x: lx + 3, y: min(y1 - 4, max(y0 + 4, ly))), anchor: .leading)
            }
        }
        // Stems (DJ-10): each stem's level as a thin line in its colour, labelled where it ends up.
        for s in Stem.shown {
            guard let pts = lanes[.stem(deck, s)], pts.count > 1 else { continue }
            var path = Path()
            let shown = pts.filter { $0.0 <= plan.span + 0.01 }
            for (i, (t, v)) in shown.enumerated() {
                let p = CGPoint(x: x(start + t * rate), y: y1 - CGFloat(v) * (y1 - y0) + CGFloat(s.rawValue))
                i == 0 ? path.move(to: p) : path.addLine(to: p)
            }
            ctx.stroke(path, with: .color(Theme.stem(s).opacity(0.9)), style: StrokeStyle(lineWidth: 1.2))
            if let change = shown.dropFirst().first(where: { $0.1 != shown.first?.1 }) {
                let lx = x(start + change.0 * rate)
                ctx.draw(Text(s.name.uppercased()).font(.system(size: 7, weight: .heavy)).foregroundColor(Theme.stem(s)),
                         at: CGPoint(x: lx + 3, y: y1 - CGFloat(change.1) * (y1 - y0) - 6), anchor: .leading)
            }
        }
        // The echo: a mark where it catches the outgoing track.
        if let echo = lanes[.echo(deck)], let on = echo.first(where: { $0.1 > 0 }) {
            let ex = x(start + on.0 * rate)
            ctx.fill(Path(CGRect(x: ex - 0.5, y: top, width: 1, height: h - top)), with: .color(gold.opacity(0.8)))
            ctx.draw(Text("ECHO").font(.system(size: 7, weight: .heavy)).foregroundColor(gold), at: CGPoint(x: ex + 3, y: h - 10), anchor: .leading)
        }
    }
}
