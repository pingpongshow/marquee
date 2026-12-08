import MarqueeKit
import SwiftUI

/// Your listening and watching (ADM-4, MUSIC-11's "year in music").
struct StatsView: View {
    @Environment(AppSession.self) private var app
    @State private var days = 30
    @State private var stats: Schemas.Stats?
    @State private var error: String?

    var body: some View {
        List {
            Picker(t("Period"), selection: $days) {
                Text(t("7 days")).tag(7)
                Text(t("30 days")).tag(30)
                Text(t("Year")).tag(365)
                Text(t("All time")).tag(0)
            }
            .pickerStyle(.segmented)
            .macLabelsHidden()
            // Year in music (MUSIC-22).
            RecapCard().listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                #if !os(tvOS)
                .listRowSeparator(.hidden)
                #endif
            if let error { Text(error).foregroundStyle(.red) }
            if let s = stats {
                if s.plays == 0 {
                    Text(t("Nothing played in this period.")).foregroundStyle(.secondary)
                } else {
                    Section {
                        LabeledContent(t("Plays"), value: s.plays.formatted(.number.locale(appLocale())))
                        LabeledContent(t("Watched"), value: hours(Double(s.videoHours)))
                        LabeledContent(t("Listened"), value: hours(Double(s.musicHours)))
                    }
                    top(t("Top artists"), s.artists)
                    top(t("Top albums"), s.albums)
                    top(t("Top tracks"), s.tracks, trackRadio: true)
                    top(t("Top movies"), s.movies)
                    top(t("Top shows"), s.shows)
                }
            } else if error == nil {
                ProgressView()
            }
        }
        // Without a year in music the recap row is empty: no 44-point blank band for it.
        .environment(\.defaultMinListRowHeight, 0)
        .fittingNavigationTitle(t("Your Stats"))
        .task(id: days) {
            do { stats = try await app.stats(days: days); error = nil } catch { self.error = error.localizedDescription }
        }
    }

    @ViewBuilder private func top(_ title: String, _ list: [Schemas.StatsCount], trackRadio: Bool = false) -> some View {
        if !list.isEmpty {
            Section(title) {
                ForEach(Array(list.enumerated()), id: \.offset) { i, c in
                    if trackRadio, let id = c.id {
                        HStack(spacing: 4) {
                            row(i, c)
                            TrackRadioButton(trackID: id)
                        }
                    } else {
                        row(i, c)
                    }
                }
            }
        }
    }

    @ViewBuilder private func row(_ i: Int, _ c: Schemas.StatsCount) -> some View {
        let label = HStack {
            Text("\(i + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 22, alignment: .trailing)
            VStack(alignment: .leading) {
                Text(c.title).lineLimit(1)
                if let sub = c.subtitle { Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer()
            Text(tn("{count} play", "{count} plays", c.plays)).font(.caption).foregroundStyle(.secondary)
        }
        if let id = c.id {
            NavigationLink(value: Route.item(id)) { label }
        } else {
            label
        }
    }

    private func hours(_ h: Double) -> String {
        h >= 1 ? t("{hours} h", ["hours": h.formatted(.number.precision(.fractionLength(1)).locale(appLocale()))]) : tn("{count} min", "{count} min", Int((h * 60).rounded()))
    }
}
