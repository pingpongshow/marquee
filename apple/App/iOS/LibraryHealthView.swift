import MarqueeKit
import SwiftUI

/// Library health (ADM-11, admin): checks for duplicates, unmatched titles, missing files and
/// more, each with the items it found.
struct LibraryHealthView: View {
    @Environment(AppSession.self) private var app
    @State private var checks: [HealthCheck]?
    @State private var error: String?

    var body: some View {
        List {
            if let error { ErrorBanner(message: error) }
            if let checks {
                ForEach(checks, id: \.id) { c in
                    if c.available == false {
                        row(c).opacity(0.45)
                    } else {
                        NavigationLink { HealthIssuesView(check: c) } label: { row(c) }
                    }
                }
            } else if error == nil {
                ProgressView()
            }
        }
        .fittingNavigationTitle(t("Library Health"))
        .task { await load() }
        .refreshable { await load() }
    }

    private func row(_ c: HealthCheck) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Circle().fill(c.available == false ? Color.secondary : severityColor(c.severity)).frame(width: 10, height: 10).padding(.top, 6)
            VStack(alignment: .leading, spacing: 3) {
                Text(c.title).font(.headline)
                // All of it: a List row can measure a longer language's a line short (USER-24).
                Text(c.description).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if c.available == false { Text(t("Unavailable")).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                if let n = c.repairing, n > 0 { Text(t("Repairing {count}…", ["count": n])).font(.caption.weight(.semibold)).foregroundStyle(.orange) }
            }
            Spacer()
            if c.available != false {
                Text(c.count.formatted(.number.locale(appLocale()))).font(.callout.monospacedDigit().weight(.semibold))
                    .foregroundStyle(c.count == 0 ? Color.secondary : severityColor(c.severity))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("check-\(c.id.rawValue)")
    }

    private func load() async {
        do { checks = try await app.libraryHealth(); error = nil } catch { self.error = error.localizedDescription }
    }
}

func severityColor(_ s: HealthCheck.SeverityPayload) -> Color {
    switch s {
    case .error: .red
    case .warning: .orange
    case .info: .blue
    }
}

/// What one check found, a page at a time, with Open, Refresh Metadata, Fix Match, Bazarr and
/// Ignore (with undo). Duplicates open a side-by-side comparison of their files; Frame timing
/// errors can be repaired, one file or all of them, and show their repairs' progress.
struct HealthIssuesView: View {
    @Environment(AppSession.self) private var app
    let check: HealthCheck
    @State private var issues: [HealthIssue] = []
    @State private var total = 0
    @State private var loading = false
    @State private var loaded = false
    @State private var error: String?
    @State private var notice: String?
    /// The last ignored issue, for Undo.
    @State private var ignored: (issue: HealthIssue, index: Int)?
    @State private var open: Int64?
    @State private var matching: Item?
    @State private var bazarr: Item?
    @State private var comparing: HealthIssue?
    @State private var repairing = 0

    /// Repairs move on by themselves: followed while any shown is waiting or running.
    private var following: Bool {
        issues.contains { $0.repair.map { $0.state != .failed } ?? false }
    }

    var body: some View {
        List {
            if let error { ErrorBanner(message: error) }
            Section {
                Text(check.description).font(.footnote).foregroundStyle(.secondary)
                if check.repairable == true, total > 0 {
                    Button(t("Repair All"), systemImage: "wrench.and.screwdriver") { repair(nil) }
                        .accessibilityIdentifier("repairAll")
                }
                if repairing > 0 {
                    Text(tn("{count} repair waiting or running, two at a time.", "{count} repairs waiting or running, two at a time.", repairing))
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            if loaded && issues.isEmpty {
                ContentUnavailableView(t("Nothing to fix"), systemImage: "checkmark.seal", description: Text(t("This check found nothing.")))
            }
            ForEach(Array(issues.enumerated()), id: \.element.item.id) { i, issue in
                issueRow(issue)
                    .onAppear { if i >= issues.count - 10 { Task { await loadMore() } } }
                    .swipeActions { Button(t("Ignore")) { ignore(issue) }.tint(.gray) }
            }
            if loading { ProgressView() }
        }
        .navigationTitle(check.title)
        .safeAreaInset(edge: .bottom) { banner }
        .navigationDestination(item: $open) { ItemDetailView(id: $0) }
        .sheet(item: $matching) { FixMatchSheet(item: $0) }
        .sheet(item: $bazarr) { BazarrSheet(item: $0) }
        .navigationDestination(item: $comparing) { DuplicateCompareView(issue: $0, onDeleted: { await reload() }) }
        .task { await loadMore() }
        .task(id: following) {
            while following, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                await refreshShown()
            }
        }
        .refreshable { await reload() }
    }

    private func issueRow(_ issue: HealthIssue) -> some View {
        let it = issue.item
        return HStack(alignment: .top, spacing: 12) {
            ArtworkView(item: it, shape: PosterShape.for(it) == .wide ? .wide : PosterShape.for(it), width: 54)
                .frame(width: 54)
            VStack(alignment: .leading, spacing: 3) {
                Text(it._type == .episode ? "\(it.grandparentTitle ?? "") · \(it.title)" : it.title).font(.headline).lineLimit(2)
                Text(issue.detail).font(.callout).foregroundStyle(.secondary)
                if let path = issue.path { Text(path).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(2) }
                if let others = issue.related, !others.isEmpty {
                    Text(t("Other copies:") + " " + others.map { [$0.title, $0.year.map(String.init)].compactMap { $0 }.joined(separator: " ") }.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let r = issue.repair { repairStatus(r) }
                if check.id == .frameTiming, issue.repairable == false {
                    Text(t("Only MP4 and MOV files can be repaired; this one is converted while playing.")).font(.caption).foregroundStyle(.secondary)
                }
                if check.id == .duplicates, let files = issue.files, files.count > 1 {
                    Button(tn("Compare {count} File", "Compare {count} Files", files.count), systemImage: "rectangle.split.3x1") { comparing = issue }
                        .buttonStyle(.borderless).font(.callout.weight(.semibold))
                        .accessibilityIdentifier("compare-\(it.id)")
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
            Menu {
                Button(t("Open"), systemImage: "arrow.up.right.square") { open = it.id }
                Button(t("Refresh Metadata"), systemImage: "arrow.clockwise") { refresh(it) }
                if [.movie, .show].contains(it._type) {
                    Button(t("Fix Match…"), systemImage: "wand.and.stars") { matching = it }
                }
                if check.id == .missingSubtitles {
                    Button(t("Download with Bazarr…"), systemImage: "captions.bubble") { bazarr = it }
                }
                if issue.repairable == true, let file = issue.fileId, issue.repair == nil || issue.repair?.state == .failed {
                    Button(issue.repair == nil ? t("Repair") : t("Try Again"), systemImage: "wrench.and.screwdriver") { repair([file]) }
                }
                if let r = issue.repair, r.state != .running, let file = issue.fileId {
                    Button(r.state == .failed ? t("Dismiss") : t("Cancel Repair"), systemImage: "xmark") { cancelRepair(file) }
                }
                Button(t("Ignore"), systemImage: "eye.slash") { ignore(issue) }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).frame(width: 36, height: 36)
            }
            .accessibilityLabel(t("Actions for {title}", ["title": it.title]))
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var banner: some View {
        if let ignored {
            HStack {
                Text(t("Ignored {title}", ["title": ignored.issue.item.title])).lineLimit(1)
                Spacer()
                Button(t("Undo")) { undo() }.bold()
            }
            .padding()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .padding()
        } else if let notice {
            Text(notice).padding().frame(maxWidth: .infinity).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)).padding()
        }
    }

    @ViewBuilder private func repairStatus(_ r: FileRepair) -> some View {
        switch r.state {
        case .failed:
            Text(t("Repair failed: {error}", ["error": r.error ?? t("unknown error")])).font(.caption).foregroundStyle(.red)
        case .queued:
            Text(t("Waiting to be repaired")).font(.caption.weight(.semibold)).foregroundStyle(.orange)
        case .running:
            HStack(spacing: 8) {
                Text(t("Repairing… {percent}%", ["percent": Int((r.progress * 100).rounded())])).font(.caption.weight(.semibold)).foregroundStyle(.orange)
                ProgressView(value: Double(r.progress)).tint(.orange).frame(maxWidth: 140)
            }
        }
    }

    private func repair(_ files: [Int64]?) {
        Task {
            do {
                let n = try await app.repairFrameTiming(files)
                if files == nil {
                    notice = n == 0 ? t("Every file that can be repaired is already queued.") : tn("{count} file queued for repair.", "{count} files queued for repair.", n)
                }
                error = nil
                await refreshShown()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func cancelRepair(_ file: Int64) {
        Task {
            do {
                try await app.cancelFrameTimingRepair(file)
                await refreshShown()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Reads the issues shown again in place (repairs' progress; repaired files leave), and the
    /// check's count of repairs waiting.
    private func refreshShown() async {
        do {
            let page = try await app.healthIssues(check.id.rawValue, offset: 0, limit: max(50, issues.count))
            issues = page.items
            total = page.total
            if check.repairable == true {
                repairing = try await app.libraryHealth().first { $0.id == check.id }?.repairing ?? 0
            }
        } catch {}
    }

    private func reload() async {
        issues = []
        total = 0
        loaded = false
        await loadMore()
    }

    private func loadMore() async {
        guard !loading, !loaded || issues.count < total else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await app.healthIssues(check.id.rawValue, offset: issues.count)
            let have = Set(issues.map(\.item.id))
            issues += page.items.filter { !have.contains($0.item.id) }
            total = page.total
            loaded = true
            error = nil
            if check.repairable == true, repairing == 0 { repairing = check.repairing ?? 0 }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func ignore(_ issue: HealthIssue) {
        guard let i = issues.firstIndex(where: { $0.item.id == issue.item.id }) else { return }
        issues.remove(at: i)
        total -= 1
        ignored = (issue, i)
        notice = nil
        Task {
            do {
                try await app.setHealthIgnored(check.id.rawValue, itemID: issue.item.id, true)
            } catch {
                self.error = error.localizedDescription
                issues.insert(issue, at: min(i, issues.count))
                ignored = nil
            }
        }
    }

    private func undo() {
        guard let ig = ignored else { return }
        let (issue, i) = (ig.issue, ig.index)
        ignored = nil
        Task {
            do {
                try await app.setHealthIgnored(check.id.rawValue, itemID: issue.item.id, false)
                issues.insert(issue, at: min(i, issues.count))
                total += 1
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func refresh(_ it: Item) {
        Task {
            do {
                try await app.refreshMetadata(it.id)
                notice = t("Refreshed {title}.", ["title": it.title])
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Fix Match (admin): search the metadata provider and pick the right entry.
struct FixMatchSheet: View {
    @Environment(AppSession.self) private var app
    @Environment(\.dismiss) private var dismiss
    let item: Item
    @State private var title = ""
    @State private var year = ""
    @State private var results: [MatchCandidate]?
    @State private var busy = false
    @State private var error: String?
    /// The item's files (admins get paths), with the version label when there are several.
    @State private var files: [(path: String, version: String?)] = []

    var body: some View {
        NavigationStack {
            List {
                if !files.isEmpty {
                    Section(tn("File", "Files", files.count)) {
                        ForEach(files, id: \.path) { f in FilePathLabel(path: f.path, caption: f.version) }
                    }
                }
                Section {
                    TextField(t("Title, or a TMDB or IMDb link or ID"), text: $title).autocorrectionDisabled()
                    TextField(t("Year"), text: $year).keyboardType(.numberPad)
                    Button(t("Search")) { Task { await search() } }.disabled(busy || title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let error { Text(error).foregroundStyle(.red) }
                if let results {
                    Section(t("Matches")) {
                        if results.isEmpty { Text(t("No matches.")).foregroundStyle(.secondary) }
                        ForEach(results, id: \.id) { c in
                            Button { apply(c) } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    CachedImage(fill: c.posterUrl.flatMap(URL.init(string:)))
                                        .frame(width: 44, height: 66).background(Color.secondary.opacity(0.2)).clipShape(RoundedRectangle(cornerRadius: 4))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text([c.title, c.year.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")).foregroundStyle(.primary)
                                        if let o = c.overview { Text(o).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                                        if c.current == true { Text(t("Current match")).font(.caption.bold()).foregroundStyle(Color.marqueeGold) }
                                    }
                                }
                            }
                            .disabled(busy)
                        }
                    }
                } else if busy {
                    ProgressView()
                }
            }
            .fittingNavigationTitle(t("Fix Match"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("Cancel")) { dismiss() } } }
            .task {
                title = item.title
                year = item.year.map(String.init) ?? ""
                async let detail = try? app.item(item.id)
                await search()
                if let versions = await detail?.info.versions {
                    let many = versions.count > 1
                    files = versions.flatMap { v in v.files.compactMap { f in f.path.map { ($0, many ? v.label : nil) } } }
                }
            }
        }
    }

    private func search() async {
        busy = true
        defer { busy = false }
        do {
            results = try await app.matchCandidates(item.id, title: title, year: Int(year))
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func apply(_ c: MatchCandidate) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await app.applyMatch(item.id, c)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Integrations (admin): Seerr for requests and Bazarr for subtitles (META-12). API keys are
/// write-only: the field shows whether one is set; typing a new one replaces it.
struct IntegrationsView: View {
    @Environment(AppSession.self) private var app
    @State private var seerrURL = ""
    @State private var seerrKey = ""
    @State private var seerrKeySet = false
    @State private var bazarrURL = ""
    @State private var bazarrKey = ""
    @State private var bazarrKeySet = false
    @State private var loaded = false
    @State private var message: String?
    @State private var error: String?

    var body: some View {
        Form {
            if let error { ErrorBanner(message: error) }
            #if !MARQUEE_APP_STORE
            Section {
                TextField(text: $seerrURL) { Text(verbatim: t("Address, e.g. {example}", ["example": "http://192.168.1.20:5055"])) } // verbatim: a localized key showed the address as a blue link
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField(seerrKeySet ? t("API key (set)") : t("API key"), text: $seerrKey)
            } header: {
                Text(t("Seerr (requests)"))
            }
            #endif
            Section {
                TextField(text: $bazarrURL) { Text(verbatim: t("Address, e.g. {example}", ["example": "http://192.168.1.20:6767"])) } // verbatim: a localized key showed the address as a blue link
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("bazarrURL")
                SecureField(bazarrKeySet ? t("API key (set)") : t("API key"), text: $bazarrKey)
                    .accessibilityIdentifier("bazarrKey")
            } header: {
                Text(t("Bazarr (subtitles)"))
            } footer: {
                Text(t("Bazarr's API key is in Bazarr under Settings → General. Leave a key empty to keep the one that's set. An empty address turns the integration off."))
            }
            Section {
                Button(t("Save")) { save() }.disabled(!loaded)
                if let message { Text(message).foregroundStyle(.secondary) }
            }
        }
        .fittingNavigationTitle(t("Integrations"))
        .task { await load() }
    }

    private func load() async {
        do {
            let s = try await app.integrationSettings()
            seerrURL = s.seerrUrl ?? ""
            seerrKeySet = s.seerrApiKeySet ?? false
            bazarrURL = s.bazarrUrl ?? ""
            bazarrKeySet = s.bazarrApiKeySet ?? false
            loaded = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() {
        message = nil
        Task {
            do {
                try await app.saveIntegrations(seerrURL: seerrURL, seerrKey: seerrKey.isEmpty ? nil : seerrKey,
                                               bazarrURL: bazarrURL, bazarrKey: bazarrKey.isEmpty ? nil : bazarrKey)
                seerrKey = ""
                bazarrKey = ""
                await load()
                message = t("Saved.")
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
