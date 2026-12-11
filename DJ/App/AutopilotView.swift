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
            AsyncImage(url: app.imageURL(live?.track?.artworkId, width: 240)) { img in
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
                if let live { NowPlayingLine(deck: live) }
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
            Button { ap.hearNext() } label: {
                switch ap.hearing {
                case .idle: Label("Hear it", systemImage: "headphones").frame(maxWidth: .infinity)
                case .rendering: Label("Making it…", systemImage: "hourglass").frame(maxWidth: .infinity)
                case .playing: Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
                }
            }
            .disabled(!ap.canHear && ap.hearing == .idle)
            .help(ap.canHear ? "Hear the next transition in the headphones, as it will sound, before it happens"
                             : "Hear it: once the next transition is planned, more than 20 seconds ahead")
            Button { ap.anotherWay() } label: { Label("Another way", systemImage: "arrow.triangle.2.circlepath").frame(maxWidth: .infinity) }
                .disabled(!ap.canHear)
                .help("Plan the next transition another way: a different length, and no mashup")
            Button { ap.lessEnergy() } label: { Label("Less energy", systemImage: "chevron.down").frame(maxWidth: .infinity) }
            Button { ap.moreEnergy() } label: { Label("More energy", systemImage: "chevron.up").frame(maxWidth: .infinity) }
            Button { if let t = app.liveDeck?.track { ap.moreLike(t) } } label: { Label("More like this", systemImage: "hand.thumbsup").frame(maxWidth: .infinity) }
                .help("Lean the rest of the set towards this track's sound")
                .disabled(app.liveDeck?.track == nil)
            Button { if let t = app.liveDeck?.track { ap.lessLike(t) } } label: { Label("Less like this", systemImage: "hand.thumbsdown").frame(maxWidth: .infinity) }
                .help("Lean the rest of the set away from this track's sound (it keeps playing; Mix now skips it)")
                .disabled(app.liveDeck?.track == nil)
            Menu {
                Button("Never play this", role: .destructive) { if let id = app.liveDeck?.track?.id { ap.ban(id) } }
                Button("Add to set") { if let t = app.liveDeck?.track { app.setModel.add([t]) } }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(app.liveDeck?.track == nil)
                .help("Never play this track again, or add it to the set")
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
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(ap.liked, id: \.id) { t in tasteChip(ap, t, more: true) }
                        ForEach(ap.avoided, id: \.id) { t in tasteChip(ap, t, more: false) }
                    }
                }
                Spacer()
            }
            .padding(10)
            Divider()
            if ap.queue.isEmpty {
                ContentUnavailableView(ap.running ? "Choosing…" : "Nothing planned", systemImage: "sparkles",
                                       description: Text(ap.running ? "Autopilot keeps four tracks planned ahead. Drag a track here to play it next." : "Start Autopilot, or pick a goal on the right."))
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
                            KeyChip(code: p.track.camelot.map { Camelot.shifted($0, by: p.keyShift) }, estimated: p.track.estimated == true, shift: p.keyShift)
                            Menu {
                                if i > 0 { Button("Play next") { ap.playNext(p.track) } }
                                Button("Move up") { ap.move(p.id, by: -1) }.disabled(i == 0)
                                Button("Move down") { ap.move(p.id, by: 1) }.disabled(i == ap.queue.count - 1)
                                Divider()
                                Button("Something else") { ap.somethingElse(p.id) }
                                Button("More like this") { ap.moreLike(p.track) }
                                Button("Less like this") { ap.lessLike(p.track) }
                                Divider()
                                Button("Don't play this now") { ap.remove(p.id) }
                                Button("Never play this") { ap.ban(p.id) }
                                Button("Add to set") { app.setModel.add([p.track]) }
                            } label: { Image(systemName: "ellipsis.circle") }
                                .menuStyle(.borderlessButton)
                                .frame(width: 26)
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(p.chosen ? Theme.gold.opacity(0.12) : Theme.panel2))
                    }
                }
                .padding(8)
            }
        }
        .frame(maxHeight: .infinity)
        .panel()
        .dropDestination(for: String.self) { items, _ in
            guard ap.running, let t = app.draggedTrack(items) else { return false }
            ap.playNext(t)
            return true
        }
    }

    private func tasteChip(_ ap: Autopilot, _ t: DJTrack, more: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: more ? "hand.thumbsup.fill" : "hand.thumbsdown.fill").font(.system(size: 9))
            Text(t.title).lineLimit(1).frame(maxWidth: 120)
            Button { ap.forgetTaste(t.id) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }.buttonStyle(.borderless)
        }
        .font(.caption)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Capsule().fill((more ? Color.green : Theme.red).opacity(0.2)))
        .help(more ? "More like \(t.title) this set" : "Less like \(t.title) this set")
    }

    private func goal(_ ap: Autopilot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The goal").font(.headline)
            if let e = ap.explanation { Text(e).foregroundStyle(Theme.muted) }
            if let arc = ap.arc {
                ArcView(goal: arc, startedAt: ap.startedAt).frame(height: 110)
            }
            Text("Music").font(.caption).foregroundStyle(Theme.muted)
            MusicButton()
            Text("Mix style").font(.caption).foregroundStyle(Theme.muted)
            MixStylePicker()
            Text("Mashups").font(.caption).foregroundStyle(Theme.muted)
            MashupPicker()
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
                Button("Send", action: send).disabled(request.isEmpty || ap.thinking || !app.aiAvailable)
            }
            if !app.aiAvailable {
                Text("\(app.aiUnavailableReason) The presets still work.")
                    .font(.caption).foregroundStyle(.yellow)
            }
            Spacer()
            Text(app.serverReady ? "Autopilot uses the analysis and suggestions, plans each transition to the beat and keeps the next tracks downloaded, so it plays on if the server drops out."
                 : "Autopilot uses the analysis and suggestions made on this Mac and plans each transition to the beat.")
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

/// Mashups off, at transitions, or throughout (DJ-10), with what it means.
struct MashupPicker: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 4) {
            Picker("Mashups", selection: $app.mashups) {
                ForEach(MashupMode.allCases) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(!app.stems.isOn)
            Text(!app.stems.isOn ? "Mashups need stems: turn them on in Settings → Stems."
                 : app.mashups != .off && app.autopilot.style == .full ? "\(app.mashups.explanation) Not with Full tracks: choose Club or Quick mix."
                 : app.mashups.explanation)
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            if app.autopilot.running, case .set = app.autopilot.source, let m = MashupMode(rawValue: app.setModel.file.mashups ?? ""), m != app.mashups {
                Text("The set playing has its own: \(m.name).").font(.caption).foregroundStyle(Theme.gold)
            }
        }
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

/// "Music: Electronic": opens the choice of genre families and genres, only or preferred.
struct MusicButton: View {
    var compact = false
    @Environment(AppModel.self) private var app
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "music.note.list")
                Text(compact ? app.musicSummary : "Music: \(app.musicSummary)").lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .frame(maxWidth: .infinity)
        }
        .help("Which music the AI plays: all of it, or genres and styles you choose")
        .popover(isPresented: $open, arrowEdge: .bottom) { MusicChooser().environment(app) }
    }
}

struct MusicChooser: View {
    @Environment(AppModel.self) private var app
    @State private var search = ""

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Music").font(.headline)
                Spacer()
                Button("All music") { app.musicFamilies = []; app.musicGenres = [] }.disabled(app.allMusic)
            }
            Picker("", selection: $app.genresOnly) {
                Text("Only these").tag(true)
                Text("Prefer these").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("Only: nothing else is played. Prefer: these come first, others still fit in")
            if app.genres == nil {
                if app.genresLoaded {
                    Text("Choosing genres needs Marquee 1.14.1 or later on the server.").font(.caption).foregroundStyle(.yellow)
                } else {
                    ProgressView().controlSize(.small).task { await app.loadGenres() }
                }
            }
            Text("Styles").font(.caption).foregroundStyle(Theme.muted)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 4) {
                ForEach(families, id: \.0) { f, n in
                    Toggle(isOn: Binding(get: { app.musicFamilies.contains(f) }, set: { on in
                        if on { app.musicFamilies.append(f) } else { app.musicFamilies.removeAll { $0 == f } }
                    })) {
                        Text(f.name) + Text(n.map { "  \($0.formatted())" } ?? "").foregroundColor(Theme.muted)
                    }
                    .toggleStyle(.checkbox)
                }
            }
            if let g = app.genres, !g.genres.isEmpty {
                Text("Genres in your library").font(.caption).foregroundStyle(Theme.muted)
                TextField("Search genres", text: $search).textFieldStyle(.roundedBorder)
                List {
                    ForEach(g.genres.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }, id: \.name) { genre in
                        Toggle(isOn: Binding(get: { app.musicGenres.contains(genre.name) }, set: { on in
                            if on { app.musicGenres.append(genre.name) } else { app.musicGenres.removeAll { $0 == genre.name } }
                        })) {
                            HStack {
                                Text(genre.name)
                                Spacer()
                                Text(genre.tracks.formatted()).foregroundStyle(Theme.muted).monospacedDigit()
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .frame(height: 180)
            }
            Text(app.allMusic ? "Everything in your library can be played." :
                 app.genresOnly ? "Only tracks in these styles and genres are played. Tracks with no genre tag are left out."
                                : "These come first; other tracks still fit in when they mix much better.")
                .font(.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 380)
    }

    /// Every family, with its track count when the server says.
    private var families: [(GenreFamily, Int?)] {
        let counts = Dictionary((app.genres?.families ?? []).map { ($0.id, $0.tracks) }, uniquingKeysWith: { a, _ in a })
        let all = GenreFamily.allCases
        guard !counts.isEmpty else { return all.map { ($0, nil) } }
        return all.filter { counts[$0] != nil || app.musicFamilies.contains($0) }
            .sorted { (counts[$0] ?? 0) > (counts[$1] ?? 0) }
            .map { ($0, counts[$0]) }
    }
}

/// Autopilot's now-playing line (tempo, key, time left, section): a view of its own, as it
/// changes with the playhead (see TimeLeft).
struct NowPlayingLine: View {
    let deck: DeckModel
    var body: some View {
        HStack(spacing: 10) {
            if let bpm = deck.bpm { Text(String(format: "%.1f BPM", bpm)).monospacedDigit() }
            KeyChip(code: deck.key, estimated: deck.analysis.estimated, shift: deck.keyShift)
            Text(formatTime(deck.timeLeft, negative: true)).monospacedDigit().foregroundStyle(Theme.muted)
            if let s = deck.section { Text(s.kind.rawValue.capitalized).font(.caption).padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(Theme.section(s.kind.rawValue).opacity(0.4))) }
        }
    }
}
