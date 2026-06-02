import SwiftUI
import AppKit

@main
struct GameDistributionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Games") {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.downloads)
                .frame(minWidth: 720, minHeight: 460)
        }
        .windowToolbarStyle(.unified)
    }
}

/// Ensures the SwiftPM-built executable behaves as a regular foreground app (Dock icon,
/// focusable window) rather than a background agent.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
