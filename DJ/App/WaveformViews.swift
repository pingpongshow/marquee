import DJEngine
import SwiftUI

/// Smooths the playhead between audio blocks so the waveform scrolls evenly at the display's rate.
@MainActor
final class PlayheadClock {
    private var lastValue = -1.0
    private var lastTime = Date.distantPast

    func position(_ deck: Deck, now: Date) -> Double {
        let p = deck.position.value
        if p != lastValue {
            lastValue = p
            lastTime = now
            return p
        }
        guard deck.isPlaying.value != 0 else { return p }
        let dt = min(0.05, now.timeIntervalSince(lastTime))
        return p + dt * deck.rate.value
    }
}

/// One deck's waveform zoomed around the playhead (the playhead in the middle).
struct ZoomedWaveform: View {
    let deck: DeckModel
    @Environment(AppModel.self) private var app
    @State private var clock = PlayheadClock()
    @State private var dragStart: Double?

    var body: some View {
        let colour = Theme.deck(deck.index)
        TimelineView(.animation(paused: !deck.playing)) { tl in
            Canvas(rendersAsynchronously: false) { ctx, size in
                let pos = clock.position(deck.deck, now: tl.date)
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
                    let xx = x(g.time(ofBeat: b))
                    let op = phrase ? 0.55 : (barStart ? 0.28 : 0.1)
                    ctx.fill(Path(CGRect(x: xx, y: 12, width: phrase ? 1.5 : 1, height: h - 12)), with: .color(.white.opacity(op)))
                    b += 1
                }
            }
        }
        // The waveform: three bands, largest first.
        if let wf = deck.waveform {
            let bins = Waveform.binsPerSecond
            let step: CGFloat = 2
            let cols = deck.app.waveformStyle.colours
            var pl = Path(), pm = Path(), ph = Path()
            var px: CGFloat = 0
            while px < w {
                let t = t0 + Double(px / w) * span
                let i = Int(t * bins)
                if i >= 0 && i < wf.count {
                    let l = CGFloat(wf.low[i]), m = CGFloat(wf.mid[i]), hi = CGFloat(wf.high[i])
                    pl.addRect(CGRect(x: px, y: mid - amp * l, width: step, height: 2 * amp * l))
                    pm.addRect(CGRect(x: px, y: mid - amp * m * 0.8, width: step, height: 2 * amp * m * 0.8))
                    ph.addRect(CGRect(x: px, y: mid - amp * hi * 0.55, width: step, height: 2 * amp * hi * 0.55))
                }
                px += step
            }
            let played = Path(CGRect(x: 0, y: 0, width: w / 2, height: h))
            ctx.fill(pl, with: .color(cols.low))
            ctx.fill(pm, with: .color(cols.mid))
            ctx.fill(ph, with: .color(cols.high))
            ctx.fill(played, with: .color(.black.opacity(0.25)))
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
        // The playhead.
        ctx.fill(Path(CGRect(x: w / 2 - 1, y: 0, width: 2, height: h)), with: .color(.white))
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
                var p = Path(), ph = Path()
                let bw = w / CGFloat(o.count)
                for i in 0..<o.count {
                    let v = CGFloat(max(o.low[i], o.mid[i]))
                    p.addRect(CGRect(x: CGFloat(i) * bw, y: h / 2 + 1.5 - (h - 4) / 2 * v, width: max(1, bw), height: (h - 4) * v))
                    let hv = CGFloat(o.high[i]) * 0.6
                    ph.addRect(CGRect(x: CGFloat(i) * bw, y: h / 2 + 1.5 - (h - 4) / 2 * hv, width: max(1, bw), height: (h - 4) * hv))
                }
                ctx.fill(p, with: .color(cols.low.opacity(0.85)))
                ctx.fill(ph, with: .color(cols.high.opacity(0.7)))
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
