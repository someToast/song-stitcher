import AppKit
import SwiftUI

@main
struct SongStitcherApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var model = StitchModel()

    var body: some Scene {
        Window("Song Stitcher", id: "main") {
            ContentView()
                .environment(model)
                .onAppear { appDelegate.model = model }
        }
        .defaultSize(width: 1040, height: 920)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Tracks…") { NotificationCenter.default.post(name: .addTracks, object: nil) }
                    .keyboardShortcut("o")
                Button("Clear All") { model.removeAll() }
                    .keyboardShortcut(.delete, modifiers: [.command, .shift])
                    .disabled(model.items.isEmpty)
            }
            CommandGroup(after: .saveItem) {
                Button("Export…") { NotificationCenter.default.post(name: .exportJoined, object: nil) }
                    .keyboardShortcut("e")
                    .disabled(!model.canExport)
            }
            CommandMenu("Join") {
                Button(model.player.isPlaying ? "Stop Loop" : "Loop Join") { NotificationCenter.default.post(name: .togglePlay, object: nil) }
                    .keyboardShortcut("l")
                    .disabled(!model.isReady)
                Button("Swap Tracks") { model.swap(join: model.selectedJoin) }
                    .disabled(model.joinCount == 0)
            }
        }

        Settings {
            SettingsView().environment(model)
        }
    }
}

extension Notification.Name {
    static let addTracks = Notification.Name("SongStitcher.addTracks")
    static let exportJoined = Notification.Name("SongStitcher.export")
    static let togglePlay = Notification.Name("SongStitcher.togglePlay")
}

/// Files dropped on the Dock icon or opened with the app ("open -a").
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: StitchModel? { didSet { flush() } }
    private var pending: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        pending += urls
        flush()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func flush() {
        guard let model, !pending.isEmpty else { return }
        model.add(pending)
        pending.removeAll()
    }
}
