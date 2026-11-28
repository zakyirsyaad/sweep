import AppKit
import SwiftUI

@main
struct SweepApp: App {
    @State private var app = AppModel()

    init() {
        // Needed when launched as a bare executable (swift run); harmless inside the .app bundle.
        NSApplication.shared.setActivationPolicy(.regular)
        // Lets both appearances be checked without changing the system setting: SWEEP_APPEARANCE=light|dark.
        switch ProcessInfo.processInfo.environment["SWEEP_APPEARANCE"] {
        case "light": NSApplication.shared.appearance = NSAppearance(named: .aqua)
        case "dark": NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
    }

    static let mainWindowID = "main"

    var body: some Scene {
        // A single Window (not WindowGroup): reopening from the menu bar brings back
        // the same window and its scan state instead of creating a second one.
        Window("Sweep", id: Self.mainWindowID) {
            RootView(app: app)
                .frame(minWidth: 880, minHeight: 560)
                .onAppear { NSApplication.shared.activate() }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }

        // The internal-drive glyph: the menu bar item is about the startup disk's free space.
        MenuBarExtra("Sweep", systemImage: "internaldrive") {
            MenuBarPanel(app: app)
        }
        .menuBarExtraStyle(.window)
    }
}
