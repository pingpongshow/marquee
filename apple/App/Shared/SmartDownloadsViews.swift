#if !os(tvOS)
import MarqueeKit
import SwiftUI

/// Settings → Downloads → Smart downloads: two switches (shows, music), each with its own
/// storage budget, plus Wi-Fi only. They download at the qualities chosen under Downloads.
struct SmartDownloadsSettingsView: View {
    @Environment(SmartDownloads.self) private var smart
    @Environment(AppSession.self) private var app

    var body: some View {
        @Bindable var smart = smart
        Form {
            Section {
                Toggle(t("Next episodes"), isOn: $smart.settings.showsEnabled)
                    .accessibilityIdentifier("smart.shows")
                if smart.settings.showsEnabled {
                    Picker(t("Episodes per show"), selection: $smart.settings.episodesPerShow) {
                        ForEach(SmartDownloadSettings.episodeChoices, id: \.self) { n in Text("\(n)").tag(n) }
                    }
                    budgetPicker($smart.settings.showsBudget)
                    LabeledContent(t("Using"), value: usage(.shows))
                }
            } header: {
                Text(t("Shows"))
            } footer: {
                Text(t("Keeps the next unwatched episodes of the shows on your Continue Watching downloaded, and removes them once watched. Episodes you download yourself are never removed. When the space runs out, the shows you watched longest ago go first."))
            }
            Section {
                Toggle(t("Favourites and most played"), isOn: $smart.settings.musicEnabled)
                    .accessibilityIdentifier("smart.music")
                if smart.settings.musicEnabled {
                    budgetPicker($smart.settings.musicBudget)
                    LabeledContent(t("Using"), value: usage(.music))
                }
            } header: {
                Text(t("Music"))
            } footer: {
                Text(t("Keeps the songs, albums and artists you've hearted downloaded, then what you play most and lately, as space allows."))
            }
            Section {
                Toggle(t("Wi-Fi only"), isOn: $smart.settings.wifiOnly)
            } footer: {
                Text(footer)
            }
            if smart.hasAny {
                Section {
                    Button(t("Remove Smart Downloads"), role: .destructive) { smart.removeAll() }
                        .accessibilityIdentifier("smart.removeAll")
                } footer: {
                    Text(t("Removes what smart downloads fetched. While a switch is on, it downloads them again."))
                }
            }
        }
        .fittingNavigationTitle(t("Smart Downloads"))
        .onChange(of: smart.settings) { Task { await smart.run(app) } }
    }

    private func budgetPicker(_ selection: Binding<SmartBudget>) -> some View {
        Picker(t("Storage"), selection: selection) {
            ForEach(SmartBudget.choices, id: \.self) { b in Text(b.label).tag(b) }
        }
    }

    private func usage(_ kind: SmartDownloads.Kind) -> String {
        let n = smart.entries(kind).count
        let size = smart.bytes(kind).formatted(.byteCount(style: .file).locale(appLocale()))
        return kind == .shows ? tn("{size} · {count} episode", "{size} · {count} episodes", n, ["size": size]) : tn("{size} · {count} song", "{size} · {count} songs", n, ["size": size])
    }

    private var footer: String {
        var s = t("Smart downloads run while the app is open: when it starts or comes back, and after a video ends. They use the song and video quality under Downloads. Turning a switch off removes what it downloaded.")
        if smart.running { s += "\n" + t("Checking now…") } else if let note = smart.note { s += "\n\(note)" }
        return s
    }
}

/// The Downloads page's summary of smart downloads: what each kind holds, how much space it
/// uses, its settings, and Remove Smart Downloads.
struct SmartDownloadsSection: View {
    @Environment(SmartDownloads.self) private var smart

    var body: some View {
        let on = smart.settings.showsEnabled || smart.settings.musicEnabled
        if on || smart.hasAny {
            Section {
                ForEach(SmartDownloads.Kind.allCases, id: \.self) { kind in
                    let list = smart.entries(kind)
                    if !list.isEmpty || enabled(kind) {
                        LabeledContent {
                            Text(smart.bytes(kind).formatted(.byteCount(style: .file).locale(appLocale())))
                        } label: {
                            Text(kind == .shows ? t("Next episodes") : t("Music"))
                            Text(detail(kind, list)).font(.caption)
                        }
                        .accessibilityIdentifier("smart.summary.\(kind.rawValue)")
                    }
                }
                NavigationLink(t("Smart Downloads Settings"), value: Route.settings(.smartDownloads))
                if smart.hasAny {
                    Button(t("Remove Smart Downloads"), role: .destructive) { smart.removeAll() }
                }
            } header: {
                Text(t("Smart downloads"))
            } footer: {
                if let note = smart.note { Text(note) }
            }
        }
    }

    private func enabled(_ kind: SmartDownloads.Kind) -> Bool {
        kind == .shows ? smart.settings.showsEnabled : smart.settings.musicEnabled
    }

    private func detail(_ kind: SmartDownloads.Kind, _ list: [Downloads.Entry]) -> String {
        let n = list.count, waiting = list.filter { $0.state != .done }.count
        var s: String
        if kind == .shows {
            let shows = Set(list.compactMap(\.item.grandparentId)).count
            s = tn("{count} episode of {shows}", "{count} episodes of {shows}", n, ["shows": tn("{count} show", "{count} shows", shows)])
        } else {
            s = tn("{count} song", "{count} songs", n)
        }
        if waiting > 0 { s += " · " + tn("{count} downloading", "{count} downloading", waiting) }
        if !enabled(kind) { s += " · " + t("off") }
        return s
    }
}
#endif
