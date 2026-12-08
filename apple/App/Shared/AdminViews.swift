import MarqueeKit
import SwiftUI

/// Cinema trailers (PLAY-18), admin: how many trailers play before a movie started from the
/// beginning, and an optional pre-roll video after them.
struct CinemaSettingsView: View {
    @Environment(AppSession.self) private var app
    @State private var trailers = 0
    @State private var prerollID: Int64 = 0
    @State private var prerollTitle: String?
    @State private var query = ""
    @State private var results: [Item] = []
    @State private var idText = ""
    @State private var loaded = false
    @State private var message: String?
    @State private var error: String?

    var body: some View {
        Form {
            if let error { ErrorBanner(message: error) }
            Section {
                Picker(t("Trailers before movies"), selection: $trailers) {
                    Text(t("Off")).tag(0)
                    ForEach(1...5, id: \.self) { Text("\($0)").tag($0) }
                }
            } footer: {
                Text(t("Trailers of other movies in your libraries play before a movie started from the beginning. People can turn them off in their own settings."))
            }
            Section {
                if prerollID > 0 {
                    LabeledContent(t("Pre-roll"), value: prerollTitle ?? t("Item {id}", ["id": String(prerollID)]))
                    Button(t("Clear Pre-roll"), role: .destructive) { prerollID = 0; prerollTitle = nil }
                }
                TextField(t("Search for a video"), text: $query)
                    .autocorrectionDisabled()
                ForEach(results, id: \.id) { r in
                    Button {
                        prerollID = r.id
                        prerollTitle = r.title
                        query = ""
                    } label: {
                        VStack(alignment: .leading) {
                            Text(r.title)
                            Text(r.subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    TextField(t("Or enter an item id"), text: $idText)
                        #if !os(tvOS)
                        .keyboardType(.numberPad)
                        #endif
                    Button(t("Use")) { useID() }.disabled(Int64(idText) == nil)
                }
            } header: {
                Text(t("Pre-roll video"))
            } footer: {
                Text(t("A video such as a cinema intro, played after the trailers and before the movie."))
            }
            Section {
                Button(t("Save")) { save() }.disabled(!loaded)
                if let message { Text(message).foregroundStyle(.secondary) }
            }
        }
        .fittingNavigationTitle(t("Cinema Trailers"))
        .task { await load() }
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count > 1 else { results = []; return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let found = (try? await app.search(q, limit: 10))?.groups.flatMap(\.items) ?? []
            results = Array(found.filter(\.isPlayableVideo).prefix(8))
        }
    }

    private func load() async {
        do {
            let c = try await app.cinemaSettings()
            trailers = c.trailers ?? 0
            prerollID = c.prerollItemId ?? 0
            if prerollID > 0 { prerollTitle = try? await app.item(prerollID).title }
            loaded = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func useID() {
        guard let id = Int64(idText) else { return }
        Task {
            do {
                prerollTitle = try await app.item(id).title
                prerollID = id
                idText = ""
                error = nil
            } catch {
                self.error = t("There's no item {id}.", ["id": String(id)])
            }
        }
    }

    private func save() {
        message = nil
        Task {
            do {
                try await app.saveCinemaSettings(trailers: trailers, prerollItemID: prerollID)
                message = t("Saved.")
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Users (admin): the household and friends (USER-13), and invites for friends.
struct UsersView: View {
    @Environment(AppSession.self) private var app
    @State private var users: [User] = []
    @State private var invites: [Invite] = []
    @State private var inviting = false
    @State private var error: String?

    var body: some View {
        Form {
            if let error { ErrorBanner(message: error) }
            Section(t("Household")) {
                ForEach(users.filter { $0.restrictions.friend != true }, id: \.id) { userRow($0) }
            }
            Section {
                let friends = users.filter { $0.restrictions.friend == true }
                if friends.isEmpty { Text(t("No friends yet.")).foregroundStyle(.secondary) }
                ForEach(friends, id: \.id) { userRow($0) }
                Button { inviting = true } label: { Label(t("Invite a Friend"), systemImage: "person.badge.plus") }
            } header: {
                Text(t("Friends"))
            } footer: {
                Text(t("Friends join with a link, sign in with their own username and password, and don't appear on this server's profile picker."))
            }
            if !invites.isEmpty {
                Section(t("Invites")) {
                    ForEach(invites, id: \.id) { inviteRow($0) }
                }
            }
        }
        .fittingNavigationTitle(t("Users"))
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $inviting, onDismiss: { Task { await load() } }) { InviteSheet() }
    }

    private func userRow(_ u: User) -> some View {
        HStack(spacing: 12) {
            AvatarView(name: u.displayName, url: u.avatarUrl, size: 36)
            VStack(alignment: .leading) {
                Text(u.displayName)
                Text(u.isAdmin ? t("Admin") : u.isManaged ? t("Managed profile") : "@\(u.username)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func inviteRow(_ i: Invite) -> some View {
        let note = (i.note?.isEmpty == false ? i.note : nil) ?? t("Invite")
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(note)
                Group {
                    switch i.status {
                    case .pending: Text(i.expiresAt.map { t("Pending · expires {date}", ["date": $0.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(appLocale()))]) } ?? t("Pending"))
                    case .used(let who): Text(t("Used by {name}", ["name": who]))
                    case .expired: Text(t("Expired"))
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(role: .destructive) { delete(i) } label: { Image(systemName: "trash") }
                #if !os(tvOS)
                .buttonStyle(.borderless)
                #endif
                .accessibilityLabel(t("Delete invite {name}", ["name": note]))
        }
    }

    private func load() async {
        do {
            users = try await app.users()
            invites = try await app.invites().sorted { $0.createdAt > $1.createdAt }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete(_ i: Invite) {
        Task {
            do {
                try await app.deleteInvite(i.id)
                invites.removeAll { $0.id == i.id }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Invite a friend (USER-13): what they may see, then a link to send.
struct InviteSheet: View {
    @Environment(AppSession.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var days = 7
    @State private var libraries: [Library] = []
    @State private var allLibraries = true
    @State private var chosen: Set<Int64> = []
    @State private var maxRating: UserRestrictions.MaxContentRatingPayload?
    @State private var allowRemote = true
    @State private var canRequest = false
    @State private var link: URL?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if let error { ErrorBanner(message: error) }
                if let link {
                    created(link)
                } else {
                    form
                }
            }
            .fittingNavigationTitle(t("Invite a Friend"))
            #if !os(tvOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(link == nil ? t("Cancel") : t("Done")) { dismiss() } }
            }
            .task { libraries = (try? await app.libraries()) ?? [] }
        }
    }

    @ViewBuilder private var form: some View {
        Section {
            TextField(t("Note (who it's for)"), text: $note)
            #if !os(tvOS)
            Stepper(tn("Link expires in {count} day", "Link expires in {count} days", days), value: $days, in: 1...90)
            #else
            Picker(t("Link expires in"), selection: $days) {
                ForEach([1, 3, 7, 14, 30, 90], id: \.self) { Text(tn("{count} day", "{count} days", $0)).tag($0) }
            }
            #endif
        }
        Section(t("Libraries")) {
            Toggle(t("All libraries"), isOn: $allLibraries)
            if !allLibraries {
                ForEach(libraries, id: \.id) { lib in
                    Toggle(lib.name, isOn: Binding(get: { chosen.contains(lib.id) },
                                                   set: { if $0 { chosen.insert(lib.id) } else { chosen.remove(lib.id) } }))
                }
            }
        }
        Section {
            Picker(t("Maximum rating"), selection: $maxRating) {
                Text(t("No limit")).tag(UserRestrictions.MaxContentRatingPayload?.none)
                ForEach(UserRestrictions.MaxContentRatingPayload.allCases.filter { $0 != ._empty_ }, id: \.self) {
                    Text($0.rawValue).tag(UserRestrictions.MaxContentRatingPayload?.some($0))
                }
            }
            Toggle(t("Allow streaming away from home"), isOn: $allowRemote)
            Toggle(t("Can request titles"), isOn: $canRequest)
        }
        Section {
            Button { create() } label: {
                if busy { ProgressView() } else { Text(t("Create Invite")) }
            }
            .disabled(busy || (!allLibraries && chosen.isEmpty))
        }
    }

    @ViewBuilder private func created(_ link: URL) -> some View {
        Section {
            Text(link.absoluteString).font(.callout.monospaced())
                #if !os(tvOS)
                .textSelection(.enabled)
                #endif
                .accessibilityIdentifier("inviteLink")
            #if !os(tvOS)
            ShareLink(item: link, subject: Text(t("Join me on {server}", ["server": app.server?.name ?? "Marquee"])),
                      message: Text(t("Here's an invite to my Marquee server."))) {
                Label(t("Share Link"), systemImage: "square.and.arrow.up")
            }
            #endif
        } header: {
            Text(t("Send this link"))
        } footer: {
            Text(t("The link must use an address your friend can reach (for example your Tailscale or public address). It works once."))
        }
    }

    private func create() {
        busy = true
        error = nil
        var r = UserRestrictions()
        r.libraryIds = allLibraries ? nil : Array(chosen).sorted()
        r.maxContentRating = maxRating
        r.allowRemote = allowRemote
        r.canRequest = canRequest
        Task {
            defer { busy = false }
            do {
                link = try await app.createInvite(note: note.trimmingCharacters(in: .whitespaces), expiresDays: days, restrictions: r).link
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
