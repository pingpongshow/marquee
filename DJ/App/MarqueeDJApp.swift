import AppKit
import DJEngine
import SwiftUI

@main
struct MarqueeDJApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel()
    @State private var showShortcuts = false

    var body: some Scene {
        Window("Marquee DJ", id: "main") {
            RootView()
                .environment(app)
                .frame(minWidth: 1100, minHeight: 700)
                .sheet(isPresented: $showShortcuts) { ShortcutsView() }
                .onOpenURL { url in app.setModel.open(url); app.workspace = .set }
                .onAppear { delegate.app = app }
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Set") { app.setModel.new(); app.workspace = .set }.keyboardShortcut("n")
                Button("Open Set…") { app.setModel.openPanel(); app.workspace = .set }.keyboardShortcut("o")
                Menu("Open Recent") {
                    ForEach(app.setModel.recents, id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) { app.setModel.open(url); app.workspace = .set }
                    }
                }
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save Set") { app.setModel.save() }.keyboardShortcut("s")
                Button("Save Set As…") { app.setModel.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Duplicate Set") { app.setModel.duplicate() }
                Button("Revert to Saved") { app.setModel.revert() }.disabled(app.setModel.fileURL == nil || !app.setModel.dirty)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { app.setModel.undo() }.keyboardShortcut("z").disabled(!app.setModel.canUndo)
                Button("Redo") { app.setModel.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!app.setModel.canRedo)
            }
            CommandMenu("Mix") {
                Button("Mix") { app.workspace = .mix }.keyboardShortcut("1")
                Button("Set") { app.workspace = .set }.keyboardShortcut("2")
                Button("Autopilot") { app.workspace = .autopilot }.keyboardShortcut("3")
                Button("Track Prep") { app.workspace = .prep }.keyboardShortcut("5")
                Button("Library on This Mac") { app.workspace = .library }.keyboardShortcut("6")
                Toggle("Four Decks", isOn: Binding(get: { app.deckCount == 4 }, set: { app.deckCount = $0 ? 4 : 2 })).keyboardShortcut("4")
                Toggle("Performance Layout", isOn: Binding(get: { app.performance }, set: { app.performance = $0 }))
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Divider()
                Button(app.mixPaused ? "Play Mix (Space)" : "Pause Mix (Space)") { app.toggleMixPause() }.disabled(!app.canPauseMix)
                Divider()
                Button("AI Off") { app.aiMode = .off }.keyboardShortcut("0", modifiers: [.command, .option])
                Button("AI Assist") { app.aiMode = .assist }.keyboardShortcut("1", modifiers: [.command, .option])
                Button("Autopilot On") { app.aiMode = .autopilot }.keyboardShortcut("2", modifiers: [.command, .option])
                Divider()
                Button(app.recordingStarted == nil ? "Start Recording" : "Stop Recording") { app.toggleRecording() }.keyboardShortcut("r")
            }
            CommandGroup(replacing: .help) {
                Button("Keyboard Shortcuts") { showShortcuts = true }.keyboardShortcut("/")
            }
        }

        Settings {
            SettingsView().environment(app)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var app: AppModel?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Never quit silently in the middle of a mix or with an unsaved set.
    @MainActor
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let app else { return .terminateNow }
        if app.setModel.dirty && !app.setModel.isEmpty {
            if app.setModel.fileURL != nil {
                app.setModel.save()
            } else {
                let a = NSAlert()
                a.messageText = "Save “\(app.setModel.file.name)” before quitting?"
                a.addButton(withTitle: "Save…")
                a.addButton(withTitle: "Don't Save")
                a.addButton(withTitle: "Cancel")
                switch a.runModal() {
                case .alertFirstButtonReturn: if !app.setModel.saveAs() { return .terminateCancel }
                case .alertSecondButtonReturn: break
                default: return .terminateCancel
                }
            }
        }
        if app.decks.contains(where: \.playing) || app.recordingStarted != nil {
            let a = NSAlert()
            a.messageText = app.recordingStarted != nil ? "Stop recording and quit?" : "Music is playing. Quit anyway?"
            a.addButton(withTitle: "Quit")
            a.addButton(withTitle: "Cancel")
            if a.runModal() != .alertFirstButtonReturn { return .terminateCancel }
            if app.recordingStarted != nil { app.toggleRecording() }
        }
        app.engine.stop()
        StemSeparator.close()
        app.stems.clearSession()
        return .terminateNow
    }
}
