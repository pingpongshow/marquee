import DJEngine
import MarqueeAPI
import SwiftUI

/// Set: the open set as a list of tracks with the transitions between them, an inspector for
/// what's selected, an energy line across the set, and the browser to add tracks (DJ-8).
struct SetView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let set = app.setModel!
        VStack(spacing: 6) {
            header(set)
            HStack(alignment: .top, spacing: 6) {
                VStack(spacing: 6) {
                    SetShape().frame(height: 110).panel()
                    SetList()
                }
                SetInspector().frame(width: 300)
            }
            BrowserView(showSuggestions: true).frame(minHeight: 200, idealHeight: 260)
        }
        .padding(6)
    }

    private func header(_ set: SetModel) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                TextField("Set name", text: Binding(get: { set.file.name }, set: { set.rename($0) }))
                    .textFieldStyle(.plain)
                    .font(.title2.weight(.semibold))
                Text("\(set.file.tracks.count) tracks · \(formatTime(set.durationSeconds))\(set.dirty ? " · edited" : "")\(set.fileURL == nil ? " · not saved" : "")")
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            Spacer()
            SetFileButtons(set: set)
            Divider().frame(height: 18)
            Button { set.undo() } label: { Image(systemName: "arrow.uturn.backward") }.disabled(!set.canUndo).help("Undo")
            Button { set.redo() } label: { Image(systemName: "arrow.uturn.forward") }.disabled(!set.canRedo).help("Redo")
            Button("Build with AI…") { app.buildSet(from: nil) }
            if app.stems.isOn { stemsButton(set) }
            Menu("Play") {
                Button("As written") { play(.asWritten) }
                Button("As a guide (you mix)") { play(.guide) }
                Button("Adapted (AI may change it)") { play(.adapted) }
            }
            .disabled(set.isEmpty)
            .fixedSize()
            .help("As written: Autopilot plays every track and transition. As a guide: the next track goes on the free deck and you mix. Adapted: Autopilot follows the set but may change it")
        }
        .padding(.horizontal, 6)
    }

    /// Stems for the whole set, made ahead on this Mac and kept on disk (DJ-10).
    @ViewBuilder private func stemsButton(_ set: SetModel) -> some View {
        let stems = app.stems!
        if let p = stems.setProgress {
            HStack(spacing: 4) {
                ProgressView(value: Double(p.done), total: Double(max(1, p.total))).frame(width: 60)
                Text("Stems \(p.done + 1) of \(p.total)").font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                Button { stems.stopSet() } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).help("Stop preparing stems")
            }
        } else if !set.isEmpty, stems.canPrepareSet, stems.setReady == set.file.tracks.map(\.itemID) {
            Label("Stems Ready", systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(Theme.muted)
                .help("Every track of this set has its stems on disk")
        } else {
            Button("Prepare Stems") { stems.prepareSet(set.file.tracks.map(\.itemID)) }
                .disabled(set.isEmpty || !stems.canPrepareSet)
                .help(stems.canPrepareSet
                      ? "Separate every track of the set into stems now, on this Mac, and keep them on disk so they're ready when it plays"
                      : "Stems for a set are kept on disk: in Settings → Stems, keep them until Marquee DJ quits or in a folder")
        }
    }

    private func play(_ how: Autopilot.SetPlay) {
        if how == .guide {
            app.aiMode = .assist
            app.autopilot.start(.set(.guide))
            app.workspace = .mix
        } else {
            app.autopilot.stop()
            app.aiMode = .autopilot
            app.autopilot.start(.set(how))
            app.workspace = .autopilot
        }
    }
}

/// The set's tracks, with each transition between them as a row of its own.
struct SetList: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let set = app.setModel!
        ScrollView {
            LazyVStack(spacing: 0) {
                if set.isEmpty {
                    ContentUnavailableView("An empty set", systemImage: "square.stack",
                                           description: Text("Drag tracks here from the browser, or use Build with AI."))
                        .padding(.vertical, 40)
                }
                ForEach(Array(set.file.tracks.enumerated()), id: \.element.uid) { i, st in
                    trackRow(i, st)
                    if i < set.file.tracks.count - 1 { transitionRow(i) }
                }
            }
            .padding(6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panel()
        .dropDestination(for: String.self) { items, _ in
            let tracks = items.compactMap { s -> DJTrack? in
                guard s.hasPrefix(AppModel.dragPrefix), let id = Int64(s.dropFirst(AppModel.dragPrefix.count)) else { return nil }
                return app.knownTrack(id)
            }
            app.setModel.add(tracks)
            return !tracks.isEmpty
        }
    }

    private func trackRow(_ i: Int, _ st: SetTrack) -> some View {
        let set = app.setModel!
        let t = set.track(i)
        let missing = set.missing.contains(st.uid)
        let selected = set.selection == .track(i)
        let playingNow = app.aiMode == .autopilot && app.autopilot.source != .goal && app.autopilot.setIndex == i
        return HStack(spacing: 10) {
            Text("\(i + 1)").font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.muted).frame(width: 24)
            if playingNow { Image(systemName: "speaker.wave.2.fill").foregroundStyle(Theme.gold) }
            VStack(alignment: .leading, spacing: 1) {
                Text(st.title).font(.system(size: 13, weight: .semibold)).lineLimit(1).strikethrough(missing)
                Text(st.artist).font(.system(size: 11)).foregroundStyle(Theme.muted).lineLimit(1)
            }
            if missing {
                Label("Not on the server", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.yellow)
            }
            if !st.notes.isEmpty { Image(systemName: "note.text").foregroundStyle(Theme.muted).help(st.notes) }
            Spacer()
            Text(t?.displayBPM ?? "—").font(.system(size: 12).monospacedDigit()).frame(width: 44, alignment: .trailing)
            KeyChip(code: t?.camelot, estimated: t?.estimated == true)
            Text(formatTime(Double(st.durationMs) / 1000)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.muted).frame(width: 44)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Theme.gold.opacity(0.18) : Theme.panel2))
        .contentShape(Rectangle())
        .onTapGesture { set.selection = .track(i) }
        .onTapGesture(count: 2) { if let t { app.load(t) } }
        .draggable("marquee-dj-set-row:\(i)")
        .dropDestination(for: String.self) { items, _ in
            guard let s = items.first else { return false }
            if s.hasPrefix("marquee-dj-set-row:"), let from = Int(s.dropFirst("marquee-dj-set-row:".count)) {
                set.move(from: from, to: i)
                return true
            }
            let tracks = items.compactMap { s -> DJTrack? in
                guard s.hasPrefix(AppModel.dragPrefix), let id = Int64(s.dropFirst(AppModel.dragPrefix.count)) else { return nil }
                return app.knownTrack(id)
            }
            set.add(tracks, at: i)
            return !tracks.isEmpty
        }
        .contextMenu {
            if let t { Button("Load on a deck") { app.load(t) } }
            if let t { Button("Build a set from this track…") { app.buildSet(from: t) } }
            Button("Move up") { set.move(from: i, to: i - 1) }.disabled(i == 0)
            Button("Move down") { set.move(from: i, to: i + 2) }.disabled(i == set.file.tracks.count - 1)
            Divider()
            Button("Remove from set") { set.remove(at: i) }
        }
    }

    private func transitionRow(_ i: Int) -> some View {
        let set = app.setModel!
        let tr = set.file.transitions[i]
        let selected = set.selection == .transition(i)
        let a = set.track(i), b = set.track(i + 1)
        let tempo = a?.bpm.flatMap { ab in b?.bpm.map { bb in (bb / ab - 1) * 100 } }
        let keyOK = Camelot.compatible(a?.camelot, b?.camelot)
        return HStack(spacing: 8) {
            Rectangle().fill(Theme.line).frame(width: 1, height: 22).padding(.leading, 20)
            Image(systemName: "arrow.down").font(.system(size: 10)).foregroundStyle(Theme.muted)
            Text(tr.bars.map { "\($0) bars" } ?? "Auto").font(.system(size: 11, weight: .medium))
            if let m = tr.moves, !m.isEmpty {
                Text(m.map(TransitionNames.name).joined(separator: ", ")).font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
            if let tempo {
                Text(abs(tempo) < 0.5 ? "same tempo" : String(format: "%+.1f%% tempo", tempo))
                    .font(.system(size: 10)).foregroundStyle(abs(tempo) > 6 ? .yellow : Theme.muted)
            }
            if a?.camelot != nil && b?.camelot != nil {
                Text(keyOK ? "in key" : "key clash").font(.system(size: 10)).foregroundStyle(keyOK ? Theme.muted : .yellow)
            }
            if !tr.notes.isEmpty { Image(systemName: "note.text").font(.system(size: 10)).foregroundStyle(Theme.muted).help(tr.notes) }
            Spacer()
        }
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Theme.gold.opacity(0.12) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { set.selection = .transition(i) }
        .help("Transition from \(set.file.tracks[i].title) into \(set.file.tracks[i + 1].title)")
    }
}

enum TransitionNames {
    static func name(_ raw: String) -> String {
        switch raw {
        case "blend": "blend"
        case "bassSwap": "bass swap"
        case "filter": "filter sweep"
        case "echoOut": "echo out"
        case "cut": "cut"
        case "stems": "stem blend"
        case "vocalSwap": "vocal swap"
        case "mashupIn": "mashup in"
        case "mashupOut": "mashup out"
        case "dropSwap": "drop swap"
        default: raw
        }
    }
}

/// Edit the selected track (notes, replace) or transition (length, moves, notes).
struct SetInspector: View {
    @Environment(AppModel.self) private var app
    @State private var notes = ""

    var body: some View {
        let set = app.setModel!
        VStack(alignment: .leading, spacing: 10) {
            switch set.selection {
            case let .track(i) where set.file.tracks.indices.contains(i):
                trackInspector(set, i)
            case let .transition(i) where set.file.transitions.indices.contains(i):
                transitionInspector(set, i)
            default:
                goalInspector(set)
            }
            Spacer()
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
        .panel()
        .onChange(of: set.selection) { _, s in
            switch s {
            case let .track(i): notes = set.file.tracks[safe: i]?.notes ?? ""
            case let .transition(i): notes = set.file.transitions[safe: i]?.notes ?? ""
            default: notes = ""
            }
        }
    }

    @ViewBuilder private func trackInspector(_ set: SetModel, _ i: Int) -> some View {
        let st = set.file.tracks[i]
        let t = set.track(i)
        Text("Track \(i + 1)").font(.caption).foregroundStyle(Theme.muted)
        Text(st.title).font(.headline).lineLimit(2)
        Text("\(st.artist) · \(st.album)").foregroundStyle(Theme.muted).lineLimit(2)
        HStack {
            Text(t?.displayBPM ?? "—").monospacedDigit()
            Text("BPM").font(.caption2).foregroundStyle(Theme.muted)
            KeyChip(code: t?.camelot, estimated: t?.estimated == true)
            if let e = t?.energyLevel { Text("Energy \(e)/10").font(.caption).foregroundStyle(Theme.muted) }
        }
        if set.missing.contains(st.uid) {
            Text("This track isn't on the server any more. Select a track in the browser and replace it.")
                .font(.caption).foregroundStyle(.yellow)
        }
        if let id = app.library.selectionHint, id != st.itemID, let sel = app.knownTrack(id), sel.playable {
            Button("Replace with \(sel.title)") { set.replace(at: i, with: sel) }
        }
        Text("Notes").font(.caption).foregroundStyle(Theme.muted)
        TextEditor(text: $notes)
            .font(.system(size: 12))
            .frame(height: 90)
            .scrollContentBackground(.hidden)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panel2))
            .onSubmit { set.setNotes(track: i, notes) }
            .onChange(of: notes) { _, v in set.setNotes(track: i, v) }
        if let deck = app.decks.first(where: { $0.track?.id == st.itemID }), !deck.pads.isEmpty {
            Button("Keep deck \(deck.name)'s hot cues in the set") { set.keepCues(from: deck) }
        }
        if !st.cues.isEmpty {
            Text("\(st.cues.count) hot cue\(st.cues.count == 1 ? "" : "s") kept in the set").font(.caption).foregroundStyle(Theme.muted)
        }
        HStack {
            if let t { Button("Load on a deck") { app.load(t) } }
            Button("Remove", role: .destructive) { set.remove(at: i) }
        }
    }

    @ViewBuilder private func transitionInspector(_ set: SetModel, _ i: Int) -> some View {
        let tr = set.file.transitions[i]
        Text("Transition").font(.caption).foregroundStyle(Theme.muted)
        Text("\(set.file.tracks[i].title) → \(set.file.tracks[i + 1].title)").font(.headline).lineLimit(3)
        Picker("Length", selection: Binding(get: { tr.bars ?? 0 }, set: { v in set.setTransition(i) { $0.bars = v == 0 ? nil : v } })) {
            Text("Automatic").tag(0)
            ForEach([4, 8, 16, 32, 64], id: \.self) { Text("\($0) bars").tag($0) }
        }
        Text("Moves").font(.caption).foregroundStyle(Theme.muted)
        let current = Set(tr.moves ?? [])
        ForEach(TransitionPlan.Move.transitions, id: \.self) { m in
            Toggle(TransitionNames.name(m.rawValue).capitalized, isOn: Binding(get: { current.contains(m.rawValue) }, set: { on in
                set.setTransition(i) { t in
                    var s = Set(t.moves ?? [])
                    if on { s.insert(m.rawValue) } else { s.remove(m.rawValue) }
                    t.moves = s.isEmpty ? nil : s.sorted()
                }
            }))
            .toggleStyle(.checkbox)
            .help(m == .mashupIn ? "A whole vocal section of the next track alone over this one's music, then its own music takes over (with stems, when the tempos are close)"
                  : m == .mashupOut ? "The next track's music takes over and this track's vocal section carries on over it (with stems, when the tempos are close)"
                  : m == .dropSwap ? "This track held through its last fill or roll and cut on the downbeat it lands on, as the next track carries the beat on" : m.name)
        }
        Text("No moves chosen: Autopilot picks them from the two tracks.").font(.caption).foregroundStyle(Theme.muted)
        Text("Notes").font(.caption).foregroundStyle(Theme.muted)
        TextEditor(text: $notes)
            .font(.system(size: 12))
            .frame(height: 70)
            .scrollContentBackground(.hidden)
            .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panel2))
            .onChange(of: notes) { _, v in set.setTransition(i) { $0.notes = v } }
    }

    @ViewBuilder private func goalInspector(_ set: SetModel) -> some View {
        Text("The set").font(.headline)
        Picker("Mix style", selection: Binding(get: { MixStyle(rawValue: set.file.mixStyle ?? "") }, set: { set.setMixStyle($0) })) {
            Text("The app's choice (\(app.mixStyle.name))").tag(MixStyle?.none)
            ForEach(MixStyle.allCases) { Text($0.name).tag(MixStyle?.some($0)) }
        }
        .help("How much of each track is played when Autopilot plays this set")
        Picker("Mashups", selection: Binding(get: { MashupMode(rawValue: set.file.mashups ?? "") }, set: { set.setMashups($0) })) {
            Text("The app's choice (\(app.mashups.name))").tag(MashupMode?.none)
            ForEach(MashupMode.allCases) { Text($0.name).tag(MashupMode?.some($0)) }
        }
        .help("Mashups when Autopilot plays this set: at transitions, or within tracks as well (with stems, and Club or Quick mix)")
        if let g = set.file.goal {
            Text(g.explanation.isEmpty ? "An energy arc over \(g.durationMinutes) minutes." : g.explanation).foregroundStyle(Theme.muted)
            if !g.genres.isEmpty { Text(g.genres.joined(separator: ", ")).font(.caption) }
            Button("Remove the goal") { set.setGoal(nil) }
        } else {
            Text("Select a track or a transition to edit it. Drag rows to reorder.").foregroundStyle(Theme.muted)
        }
        if let server = set.file.serverName { Text("Made with \(server)").font(.caption).foregroundStyle(Theme.muted) }
    }
}

/// The set's shape across its length: each track a bar as high as its energy, coloured by its
/// key, the tempo as a line, the goal's arc behind, and the weak transitions flagged (DJ-8).
struct SetShape: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let set = app.setModel!
        let n = set.file.tracks.count
        let weak = (0..<max(0, n - 1)).map { set.weakness($0) }
        let bpms = (0..<n).compactMap { set.track($0)?.bpm }
        let lo = (bpms.min() ?? 120) - 2, hi = (bpms.max() ?? 128) + 2
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Text("SET SHAPE").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted)
                legend(.white.opacity(0.8), "energy")
                legend(.cyan, bpms.isEmpty ? "tempo" : String(format: "tempo %.0f–%.0f", lo + 2, hi - 2))
                Text("bars in key colours").font(.system(size: 9)).foregroundStyle(Theme.muted)
                Spacer()
                let count = weak.filter { !$0.isEmpty }.count
                if count > 0 {
                    Label("\(count) weak transition\(count == 1 ? "" : "s")", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(.yellow)
                }
            }
            GeometryReader { geo in
                let total = max(1, set.durationSeconds)
                let w = geo.size.width, h = geo.size.height
                let y = { (e: Double) -> CGFloat in h - 4 - CGFloat(e) * (h - 18) }
                let starts = Self.starts(set)
                ZStack(alignment: .topLeading) {
                    Canvas { ctx, size in
                        if let g = set.file.goal {
                            var p = Path()
                            for k in 0...60 {
                                let pt = CGPoint(x: CGFloat(k) / 60 * w, y: y(g.energy(at: Double(k) / 60 * total / 60)))
                                if k == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                            }
                            ctx.stroke(p, with: .color(Theme.gold.opacity(0.5)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        }
                        var energy = Path(), tempo = Path()
                        var tempoStarted = false
                        for (i, st) in set.file.tracks.enumerated() {
                            let t = set.track(i)
                            let e = t?.energy ?? 0.5
                            let x0 = CGFloat(starts[i].0 / total) * w, x1 = CGFloat(starts[i].1 / total) * w
                            let r = CGRect(x: x0, y: y(e), width: max(1, x1 - x0 - 1), height: h - 4 - y(e))
                            let colour = t?.camelot == nil ? Color.white : Theme.key(t?.camelot)
                            ctx.fill(Path(roundedRect: r, cornerRadius: 2),
                                     with: .color(colour.opacity(set.selection == .track(i) ? 0.75 : 0.35)))
                            if set.selection == .track(i) { ctx.stroke(Path(roundedRect: r, cornerRadius: 2), with: .color(Theme.gold), lineWidth: 1) }
                            if let k = t?.camelot, x1 - x0 > 22 {
                                ctx.draw(Text(k).font(.system(size: 9, weight: .semibold)).foregroundColor(Theme.keyText(k)),
                                         at: CGPoint(x: (x0 + x1) / 2, y: h - 10))
                            }
                            let mid = CGPoint(x: (x0 + x1) / 2, y: y(e))
                            if i == 0 { energy.move(to: mid) } else { energy.addLine(to: mid) }
                            if let b = t?.bpm {
                                let pt = CGPoint(x: (x0 + x1) / 2, y: 6 + CGFloat((hi - b) / max(1, hi - lo)) * (h - 22))
                                if tempoStarted { tempo.addLine(to: pt) } else { tempo.move(to: pt); tempoStarted = true }
                            }
                            _ = st
                        }
                        ctx.stroke(energy, with: .color(.white.opacity(0.8)), lineWidth: 1.5)
                        ctx.stroke(tempo, with: .color(.cyan.opacity(0.8)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    }
                    // The weak transitions, where the tracks meet.
                    ForEach(Array(weak.enumerated()), id: \.offset) { i, reasons in
                        if !reasons.isEmpty, i + 1 < starts.count {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10)).foregroundStyle(.yellow)
                                .position(x: CGFloat(starts[i + 1].0 / total) * w, y: 7)
                                .help("\(set.file.tracks[i].title) → \(set.file.tracks[i + 1].title): \(reasons.joined(separator: "; "))")
                                .onTapGesture { set.selection = .transition(i) }
                        }
                    }
                }
            }
        }
        .padding(6)
        .accessibilityLabel("The set's shape: energy, tempo and key per track")
        .help("Each bar is a track: its height is its energy, its colour its key. The dotted line is the tempo, the dashed one the set's goal; a warning sign marks a weak transition")
    }

    private func legend(_ c: Color, _ s: String) -> some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 1).fill(c).frame(width: 10, height: 2)
            Text(s).font(.system(size: 9)).foregroundStyle(Theme.muted)
        }
    }

    /// Where each track starts and ends in the set (seconds).
    static func starts(_ set: SetModel) -> [(Double, Double)] {
        var t = 0.0
        var out: [(Double, Double)] = []
        let play = MixStyle(rawValue: set.file.mixStyle ?? "")?.playLength
        for (i, st) in set.file.tracks.enumerated() {
            let d = Double(st.durationMs) / 1000
            let len = play.map { min(d, $0 + 15) } ?? d
            out.append((t, t + len))
            t += len - set.overlap(i)
        }
        return out
    }
}

extension SetModel {
    /// Why the transition after track `i` is weak: keys that clash, a jump in tempo (more than
    /// 6 %, counting double and half time) or in energy; empty when it's fine.
    func weakness(_ i: Int) -> [String] {
        guard let a = track(i), let b = track(i + 1) else { return [] }
        var out: [String] = []
        if let ka = a.camelot, let kb = b.camelot, !Camelot.compatible(ka, kb) {
            if let s = Camelot.shift(toMix: kb, with: ka, limit: 2) {
                out.append("\(ka) → \(kb) clash (a key shift of \(s > 0 ? "+" : "")\(s) fixes it)")
            } else {
                out.append("\(ka) → \(kb) clash")
            }
        }
        if let ba = a.bpm, let bb = b.bpm, ba > 0 {
            let r = bb / ba
            let jump = [r, r * 2, r / 2].min { abs($0 - 1) < abs($1 - 1) }! - 1
            if abs(jump) > 0.06 { out.append(String(format: "tempo %+.0f%%", jump * 100)) }
        }
        if let ea = a.energy, let eb = b.energy, abs(eb - ea) > 0.3 {
            out.append(eb > ea ? "a big jump in energy" : "a big drop in energy")
        }
        return out
    }
}

/// Write a whole set from a preset or a request, optionally starting from a track.
struct BuildSetSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var minutes = 60
    @State private var preset: Preset?
    @State private var request = ""
    @State private var seed: DJTrack?
    @State private var style = MixStyle.full

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Build a set with AI").font(.title2.weight(.semibold))
            Text(seed == nil
                 ? "Picks tracks from your library that flow into each other, following an energy arc. You can edit everything afterwards."
                 : "Starts with this track; each next one follows on from the one before in tempo, key and sound. You can edit everything afterwards.")
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            startFrom
            Picker("Length", selection: $minutes) {
                ForEach([30, 60, 90, 120, 180, 240], id: \.self) { Text("\($0) minutes").tag($0) }
            }
            LabeledContent("Music") { MusicButton() }
            Picker("Mix style", selection: $style) {
                ForEach(MixStyle.allCases) { Text($0.name).tag($0) }
            }
            .help(style.explanation)
            Picker("Shape", selection: $preset) {
                Text(seed == nil ? "From my request" : "Keep its energy").tag(Preset?.none)
                ForEach(Preset.allCases) { Text($0.name).tag(Preset?.some($0)) }
            }
            TextField(seed == nil ? "Tell the DJ, e.g. “90s house that gets deeper”" : "Optional: where to take it, e.g. “build up, then end on something mellow”",
                      text: $request, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...4)
            if !app.aiAvailable {
                Text("\(app.aiUnavailableReason) The shapes still work.").font(.caption).foregroundStyle(.yellow)
            }
            HStack {
                if app.autopilot.thinking { ProgressView().controlSize(.small); Text("Building…").foregroundStyle(Theme.muted) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Build") {
                    Task {
                        await app.autopilot.buildSet(minutes: minutes, preset: preset, request: request, from: seed, style: style)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(app.autopilot.thinking || (seed == nil && preset == nil && request.isEmpty))
            }
        }
        .padding(22)
        .frame(width: 480)
        .onAppear {
            style = app.mixStyle
            seed = app.buildSeed
            if seed == nil { preset = .warmUp }
        }
    }

    @ViewBuilder private var startFrom: some View {
        let selected = app.library.selectionHint.flatMap(app.knownTrack).flatMap { $0.playable ? $0 : nil }
        let playing = app.liveDeck?.track
        HStack(spacing: 8) {
            Text("Start from").foregroundStyle(Theme.muted)
            if let seed {
                VStack(alignment: .leading, spacing: 1) {
                    Text(seed.title).fontWeight(.semibold).lineLimit(1)
                    Text(seed.artist).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer()
                Text(seed.displayBPM).monospacedDigit().font(.caption)
                KeyChip(code: seed.camelot, estimated: seed.estimated == true)
                Button { self.seed = nil; if preset == nil && request.isEmpty { preset = .warmUp } } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .help("Let the AI pick the first track")
            } else {
                Text("AI picks the first track").lineLimit(1)
                Spacer()
                if let playing, playing.playable {
                    Button("Use the playing track") { seed = playing; preset = nil }
                }
                if let selected, selected.id != playing?.id {
                    Button("Use the selected track") { seed = selected; preset = nil }
                }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.panel2))
    }
}

/// New, Open (with recent sets) and Save for the open set, next to its name: the File menu has
/// them too (⌘N, ⌘O, ⌘S).
struct SetFileButtons: View {
    let set: SetModel

    var body: some View {
        HStack(spacing: 6) {
            Button { set.new() } label: { Label("New", systemImage: "doc.badge.plus") }
                .help("Start a new set (⌘N)")
            Menu {
                Button("Open…") { set.openPanel() }
                if !set.recents.isEmpty {
                    Section("Recent sets") {
                        ForEach(set.recents, id: \.self) { url in
                            Button(url.deletingPathExtension().lastPathComponent) { set.open(url) }
                        }
                    }
                }
            } label: {
                Label("Open", systemImage: "folder")
            } primaryAction: {
                set.openPanel()
            }
            .fixedSize()
            .help("Open a saved set (⌘O); the arrow lists recent sets")
            Menu {
                Button("Save As…") { set.saveAs() }
                Button("Duplicate") { set.duplicate() }
                Button("Revert to Saved") { set.revert() }.disabled(set.fileURL == nil || !set.dirty)
                if let url = set.fileURL {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            } label: {
                Label(set.fileURL == nil ? "Save…" : "Save", systemImage: "square.and.arrow.down")
            } primaryAction: {
                set.save()
            }
            .fixedSize()
            .disabled(set.isEmpty && set.fileURL == nil)
            .help(set.fileURL == nil ? "Save the set as a file (⌘S)" : "Save changes to “\(set.fileURL!.lastPathComponent)” (⌘S); the arrow has Save As and more")
        }
        .labelStyle(.titleAndIcon)
    }
}

/// The toolbar's Sets menu: the open set's name, and New, Open, recent sets and Save from any workspace.
struct SetsMenu: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let set = app.setModel!
        Menu {
            Section(set.file.name + (set.dirty ? " (edited)" : "")) {
                Button("Show the set") { app.workspace = .set }
            }
            Button("New Set") { if set.new() { app.workspace = .set } }
            Button("Open Set…") { set.openPanel(); app.workspace = .set }
            if !set.recents.isEmpty {
                Menu("Open Recent") {
                    ForEach(set.recents, id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) { set.open(url); app.workspace = .set }
                    }
                }
            }
            Divider()
            Button(set.fileURL == nil ? "Save Set…" : "Save Set") { set.save() }.disabled(set.isEmpty && set.fileURL == nil)
            Button("Save Set As…") { set.saveAs() }.disabled(set.isEmpty)
        } label: {
            Label("Sets", systemImage: "square.stack")
        }
        .help("Sets: new, open, recent and save (also in the File menu)")
    }
}
