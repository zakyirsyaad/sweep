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

    var body: some Scene {
        WindowGroup("Sweep") {
            RootView(app: app)
                .frame(minWidth: 880, minHeight: 560)
                .onAppear { NSApplication.shared.activate() }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
