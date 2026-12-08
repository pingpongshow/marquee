import MarqueeKit
import SwiftUI

/// Settings: changes made offline that haven't reached the server yet (USER-18). Only shown
/// while some wait.
struct PendingSyncSection: View {
    private var sync: OfflineSync { OfflineSync.shared }

    var body: some View {
        let n = sync.pendingCount
        if n > 0 {
            Section {
                LabeledContent(t("Changes waiting to sync"), value: n.formatted(.number.locale(appLocale())))
                    .accessibilityIdentifier("pendingChanges")
                if let last = sync.lastSync {
                    LabeledContent(t("Last synced")) { Text(last, format: .relative(presentation: .named)) }
                }
                Button(sync.isSyncing ? t("Syncing…") : t("Sync Now")) { Task { await sync.flush() } }
                    .disabled(sync.isSyncing)
                    .accessibilityIdentifier("syncNow")
            } header: {
                Text(t("Offline changes"))
            } footer: {
                Text(t("Ratings, watched, watchlist, comments and offline plays made while the server couldn't be reached. They're sent when it can be."))
            }
        }
    }
}
