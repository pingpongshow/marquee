import MarqueeKit
import SwiftUI

struct PersonView: View {
    @Environment(AppSession.self) private var app
    let id: Int64
    @State private var person: Person?
    @State private var error: String?

    var body: some View {
        ScrollView {
            if let p = person {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 18) {
                        ZStack {
                            Circle().fill(Color.gray.opacity(0.3))
                            Image(systemName: "person.fill").font(.largeTitle).foregroundStyle(.secondary)
                            if p.hasPhoto { CachedImage(fill: app.personPhotoURL(p.id, width: 140)) }
                        }
                        .frame(width: 120, height: 120).clipShape(Circle())
                        VStack(alignment: .leading) {
                            Text(p.name).font(.largeTitle.bold())
                            Text(tn("{count} title in your libraries", "{count} titles in your libraries", p.credits.count)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, sidePadding)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: PosterCard.defaultWidth), spacing: 14, alignment: .top)], spacing: 18) {
                        ForEach(p.credits, id: \.item.id) { c in PosterCard(item: c.item) }
                    }
                    .padding(.horizontal, sidePadding)
                }
                .padding(.vertical)
            } else if let error {
                ContentUnavailableView {
                    Label(t("Couldn't load this person"), systemImage: "person.crop.circle.badge.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button(t("Try Again")) { Task { await load() } }
                }
            } else {
                ProgressView().padding(.top, 80)
            }
        }
        // Not on the TV: it would stay at the top over the page as it scrolls (the name is in the page).
        .navigationTitle(ownTitle(person?.name))
        .task { if person == nil { await load() } }
    }

    private func load() async {
        error = nil
        do { person = try await app.person(id) } catch is CancellationError {} catch { self.error = error.localizedDescription }
    }
}
