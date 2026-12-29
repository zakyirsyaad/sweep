import AppKit
import SwiftUI
import SweepCore

/// Sweep uses system semantic colors for everything except one accent: the green
/// that marks space the user gets back. It appears on the primary action and on
/// the reclaimable segment of the capacity bar, nowhere else.
enum Theme {
    /// Filled surfaces (buttons, bar segment). White text on it is 6.37:1 in both appearances.
    static let reclaimFill = Color(nsColor: NSColor(srgbRed: 0x2F / 255, green: 0x6B / 255, blue: 0x3F / 255, alpha: 1))

    /// Text in the accent. 6.37:1 on white, 7.77:1 on the dark window background.
    static let reclaimText = Color(nsColor: NSColor(name: "reclaimText") { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0x7C / 255, green: 0xC0 / 255, blue: 0x8E / 255, alpha: 1)
            : NSColor(srgbRed: 0x2F / 255, green: 0x6B / 255, blue: 0x3F / 255, alpha: 1)
    })

    /// Warnings (permanent deletion, unreadable folders, failures). System orange is 2.2:1 on white,
    /// so this darkens it in light mode: 5.54:1 light, 8.45:1 dark.
    static let warningText = Color(nsColor: NSColor(name: "warningText") { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return isDark
            ? NSColor(srgbRed: 0xFF / 255, green: 0xB0 / 255, blue: 0x4A / 255, alpha: 1)
            : NSColor(srgbRed: 0x9A / 255, green: 0x4F / 255, blue: 0x00 / 255, alpha: 1)
    })

    /// Sizes are the focal number on every results screen; monospaced digits keep columns aligned.
    static let headlineSize = Font.system(size: 34, weight: .semibold).monospacedDigit()
    static let rowSize = Font.body.monospacedDigit()
}

enum SystemLinks {
    static let fullDiskAccess = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    static func revealInFinder(_ urls: [URL]) {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    static func abbreviated(_ url: URL) -> String {
        (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }
}

enum Plural {
    static func items(_ count: Int) -> String { count == 1 ? "1 item" : "\(count) items" }
}

extension Plural {
    static func files(_ count: Int) -> String { count == 1 ? "1 new file" : "\(count) new files" }
    static func threats(_ count: Int) -> String { count == 1 ? "1 threat" : "\(count) threats" }
}

extension ByteFormat {
    /// RAM is counted in binary units, the way Activity Monitor and About This Mac show it.
    static func memory(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .memory)
    }
}

/// Chart series colors: slots 1 to 3 of the validated reference palette, stepped separately for each appearance.
/// Light-mode aqua is 2.74:1 on the surface, so every segment is always paired with a visible value label.
enum SeriesColor {
    static let first = dynamic(light: 0x2A78D6, dark: 0x3987E5)
    static let second = dynamic(light: 0xEB6834, dark: 0xD95926)
    static let third = dynamic(light: 0x1BAF7A, dark: 0x199E70)

    private static func dynamic(light: Int, dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}
