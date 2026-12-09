import DJEngine
import MarqueeAPI
import SwiftUI

/// Autopilot: what's playing, what's next and why, the goal, and a few big controls (DJ-11).
struct AutopilotView: View {
    @Environment(AppModel.self) private var app
    @State private var request = ""

    var body: some View {
        let ap = app.autopilot!
        HStack(alignment: .top, spacing: 6) {
            VStack(spacing: 6) {
                nowPlaying(ap)
                VStack(spacing: 2) {
                    ForEach(app.decks, id: \.index) { d in ZoomedWaveform(deck: d) }
                }
                .frame(height: 150)
                controls(ap)
                queue(ap)
            }
            goal(ap).frame(width: 340)
        }
        .padding(6)
    }

    private func nowPlaying(_ ap: Autopilot) -> some View {
        let live = app.liveDeck
        return HStack(spacing: 16) {
            AsyncImage(url: app.session.imageURL(live?.track?.artworkId, width: 240)) { img in
                img.resizable().scaledToFill()
            } placeholder: {
                RoundedRectangle(cornerRadius: 8).fill(Theme.panel2).overlay(Image(systemName: "music.note").font(.largeTitle).foregroundStyle(Theme.muted))
            }
            .frame(width: 120, height: 120)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 6) {
                Text(ap.running ? "Now playing" : "Autopilot is off").font(.caption).foregroundStyle(Theme.muted)
                Text(live?.track?.title ?? "—").font(.system(size: 26, weight: .semibold)).lineLimit(1)
                Text(live?.track?.artist ?? "").font(.title3).foregroundStyle(Theme.muted).lineLimit(1)
                HStack(spacing: 10) {
                    if let bpm = live?.bpm { Text(String(format: "%.1f BPM", bpm)).monospacedDigit() }
                    KeyChip(code: live?.analysis.camelot ?? live?.track?.camelot, estimated: live?.analysis.estimated ?? false)
                    if let l = live { Text(formatTime(l.timeLeft, negative: true)).monospacedDigit().foregroundStyle(Theme.muted) }
                    if let s = live?.section { Text(s.kind.rawValue.capitalized).font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Theme.section(s.kind.rawValue).opacity(0.4))) }
                }
                if ap.running && !ap.status.isEmpty {
                    Label(ap.status, systemImage: "sparkles").foregroundStyle(Theme.gold).lineLimit(2)
                }
            }
            Spacer()
            VStack(spacing: 8) {
                if ap.running {
                    Button { ap.takeOver() } label: { Label("Take over", systemImage: "hand.raised.fill").frame(width: 130) }
                        .controlSize(.large)
                        .help("Stop Autopilot; the decks keep playing and you mix from here")
                    Button { app.aiMode = .assist } label: { Label("Stop Autopilot", systemImage: "stop.fill").frame(width: 130) }
                } else {
                    Button { app.aiMode = .autopilot } label: { Label("Start Autopilot", systemImage: "play.fill").frame(width: 150) }
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.gold)
                    if !app.setModel.isEmpty {
                        Button { app.aiMode = .autopilot; ap.stop(); ap.start(.set(.adapted)) } label: { Text("Play the open set").frame(width: 150) }
                    }
                }
            }
        }
        .padding(14)
        .panel()
    }

    private func controls(_ ap: Autopilot) -> some View {
        HStack(spacing: 8) {
            Button { ap.mixNow() } label: { Label("Mix now", systemImage: "forward.fill").frame(maxWidth: .infinity) }
                .help("Mix into the next track on the next bar")
            Button { ap.lessEnergy() } label: { Label("Less energy", systemImage: "chevron.down").frame(maxWidth: .infinity) }
            Button { ap.moreEnergy() } label: { Label("More energy", systemImage: "chevron.up").frame(maxWidth: .infinity) }
            Button(role: .destructive) { if let id = app.liveDeck?.track?.id { ap.ban(id) } } label: {
                Label("Never play this", systemImage: "hand.thumbsdown").frame(maxWidth: .infinity)
            }
            .disabled(app.liveDeck?.track == nil)
            Button { if let t = app.liveDeck?.track { app.setModel.add([t]) } } label: { Label("Add to set", systemImage: "plus").frame(maxWidth: .infinity) }
                .disabled(app.liveDeck?.track == nil)
        }
        .controlSize(.large)
        .disabled(!ap.running)
    }

    private func queue(_ ap: Autopilot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Up next").font(.headline)
                if ap.energyNudge != 0 {
                    Text(ap.energyNudge > 0 ? "energy +\(Int(ap.energyNudge * 100))" : "energy \(Int(ap.energyNudge * 100))").font(.caption).foregroundStyle(Theme.gold)
                }
                Spacer()
            }
            .padding(10)
            Divider()
            if ap.queue.isEmpty {
                ContentUnavailableView(ap.running ? "Choosing…" : "Nothing planned", systemImage: "sparkles",
                                       description: Text(ap.running ? "Autopilot keeps three tracks planned ahead." : "Start Autopilot, or pick a goal on the right."))
            }
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(Array(ap.queue.enumerated()), id: \.element.id) { i, p in
                        HStack(spacing: 10) {
                            Text("\(i + 1)").foregroundStyle(Theme.muted).frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.track.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                Text(p.track.artist).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
                                if !p.reasons.isEmpty {
                                    Text(p.reasons.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(Theme.gold.opacity(0.85)).lineLimit(2)
                                }
                            }
                            Spacer()
                            if ap.preparedIDs.contains(p.id) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Downloaded and ready")
                            } else {
                                ProgressView().controlSize(.mini).help("Getting it ready")
                            }
                            Text(p.track.displayBPM).monospacedDigit().font(.system(size: 12))
                            KeyChip(code: p.track.camelot, estimated: p.track.estimated == true)
                            Menu {
                                Button("Don't play this now") { ap.remove(p.id) }
                                Button("Never play this") { ap.ban(p.id) }
                                Button("Add to set") { app.setModel.add([p.track]) }
                            } label: { Image(systemName: "ellipsis.circle") }
                                .menuStyle(.borderlessButton)
                                .frame(width: 26)
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panel2))
                    }
                }
                .padding(8)
            }
        }
        .frame(maxHeight: .infinity)
        .panel()
    }

    private func goal(_ ap: Autopilot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The goal").font(.headline)
            if let e = ap.explanation { Text(e).foregroundStyle(Theme.muted) }
            if let arc = ap.arc {
                ArcView(goal: arc, startedAt: ap.startedAt).frame(height: 110)
            }
            Text("Mix style").font(.caption).foregroundStyle(Theme.muted)
            MixStylePicker()
            Text("Presets").font(.caption).foregroundStyle(Theme.muted)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach(Preset.allCases) { p in
                    Button { ap.choosePreset(p) } label: { Text(p.name).frame(maxWidth: .infinity) }.help(p.description)
                }
            }
            Text("Tell the DJ").font(.caption).foregroundStyle(Theme.muted)
            TextField("e.g. “an hour of deep house, then build to disco classics”", text: $request, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...5)
                .onSubmit(send)
            HStack {
                if ap.thinking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Send", action: send).disabled(request.isEmpty || ap.thinking || app.status?.aiAvailable == false)
            }
            if app.status?.aiAvailable == false {
                Text("Marquee's AI service is off, so requests can't be understood here; the presets still work. An admin can turn it on in Settings → AI.")
                    .font(.caption).foregroundStyle(.yellow)
            }
            Spacer()
            Text("Autopilot uses the server's analysis and suggestions, plans each transition to the beat and keeps the next tracks downloaded, so it plays on if the server drops out.")
                .font(.caption).foregroundStyle(Theme.muted)
        }
        .padding(14)
        .frame(maxHeight: .infinity, alignment: .top)
        .panel()
    }

    private func send() {
        let text = request
        Task {
            await app.autopilot.tell(text)
            request = ""
        }
    }
}

/// The energy arc with "now" marked.
struct ArcView: View {
    let goal: SetGoal
    let startedAt: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { tl in
            Canvas { ctx, size in
                let w = size.width, h = size.height
                let total = Double(max(1, goal.durationMinutes))
                var p = Path(), fill = Path()
                fill.move(to: CGPoint(x: 0, y: h))
                for k in 0...80 {
                    let m = Double(k) / 80 * total
                    let pt = CGPoint(x: CGFloat(m / total) * w, y: h - 4 - CGFloat(goal.energy(at: m)) * (h - 8))
                    if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                    fill.addLine(to: pt)
                }
                fill.addLine(to: CGPoint(x: w, y: h))
                fill.closeSubpath()
                ctx.fill(fill, with: .linearGradient(Gradient(colors: [Theme.gold.opacity(0.35), Theme.gold.opacity(0.02)]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
                ctx.stroke(p, with: .color(Theme.gold), lineWidth: 2)
                if let s = startedAt {
                    let m = min(total, tl.date.timeIntervalSince(s) / 60)
                    let x = CGFloat(m / total) * w
                    ctx.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: h)), with: .color(.white))
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panel2))
        .overlay(alignment: .bottomTrailing) {
            Text("\(goal.durationMinutes) min").font(.caption2).foregroundStyle(Theme.muted).padding(4)
        }
        .accessibilityLabel("Energy arc over \(goal.durationMinutes) minutes")
    }
}

/// Full tracks, Club or Quick mix, with what it means.
struct MixStylePicker: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 4) {
            Picker("Mix style", selection: $app.mixStyle) {
                ForEach(MixStyle.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(app.mixStyle.explanation).font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            if app.autopilot.running, case .set = app.autopilot.source, let m = MixStyle(rawValue: app.setModel.file.mixStyle ?? ""), m != app.mixStyle {
                Text("The set playing uses its own style: \(m.name).").font(.caption).foregroundStyle(Theme.gold)
            }
        }
    }
}
