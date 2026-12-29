import Foundation

/// Sweep's own rule set, written from Apple's documented folder conventions.
/// Rules that cost the user real work to rebuild (archives, backups, models)
/// are listed but never selected by default.
public enum JunkRules {
    /// Caches that hold state rather than disposable data, or that the system rebuilds badly.
    static let protectedCacheNames: Set<String> = [
        "CloudKit", "com.apple.bird", "com.apple.akd", "com.apple.ap.adprivacyd",
        "com.apple.containermanagerd", "com.apple.HomeKit", "FamilyCircle",
        "com.apple.amsengagementd", "com.apple.nsurlsessiond",
    ]

    /// Package managers' and tools' downloads in Library/Caches. Large and slow to fetch again,
    /// so they belong with the developer caches rather than the ones cleaned by default.
    static let developerCacheNames: Set<String> = [
        "Homebrew", "ms-playwright", "Cypress", "electron", "pip", "Yarn", "bun", "pnpm", "node-gyp",
        "CocoaPods", "org.swift.swiftpm", "go-build",
    ]

    public static let all: [JunkRule] = [
        JunkRule(
            id: "user-caches", title: "User Cache Files",
            detail: "Temporary data apps keep to load faster. Apps recreate what they need. Caches of running apps are skipped.",
            source: .childrenOf(["Library/Caches"]),
            excludedNames: protectedCacheNames.union(developerCacheNames), skipsRunningApps: true),
        JunkRule(
            id: "user-logs", title: "User Log Files",
            detail: "Activity and crash logs written by apps and macOS services.",
            source: .childrenOf(["Library/Logs"])),
        JunkRule(
            id: "xcode-derived-data", title: "Xcode Derived Data",
            detail: "Build products and indexes. Xcode rebuilds them on the next build.",
            source: .childrenOf(["Library/Developer/Xcode/DerivedData"])),
        JunkRule(
            id: "xcode-device-support", title: "Device Support Files",
            detail: "Debug symbols copied from devices you once connected. Re-copied when you connect the device again.",
            source: .childrenOf([
                "Library/Developer/Xcode/iOS DeviceSupport",
                "Library/Developer/Xcode/watchOS DeviceSupport",
                "Library/Developer/Xcode/tvOS DeviceSupport",
                "Library/Developer/Xcode/macOS DeviceSupport",
            ])),
        JunkRule(
            id: "simulator-caches", title: "Simulator Caches",
            detail: "Dyld and runtime caches for iOS simulators.",
            source: .childrenOf(["Library/Developer/CoreSimulator/Caches"])),
        JunkRule(
            id: "xcode-archives", title: "Xcode Archives",
            detail: "Archived app builds. Keep the ones you need to symbolicate crash reports for shipped versions.",
            selectedByDefault: false,
            source: .childrenOf(["Library/Developer/Xcode/Archives"])),
        JunkRule(
            id: "package-caches", title: "Developer Package Caches",
            detail: "Download caches for npm, Gradle, Cargo, Homebrew, Playwright and similar tools. Packages download again on the next install.",
            selectedByDefault: false,
            source: .paths([".npm/_cacache", ".gradle/caches", ".cargo/registry/cache"]
                + developerCacheNames.sorted().map { "Library/Caches/" + $0 })),
        JunkRule(
            id: "local-ai-models", title: "Local AI Models",
            detail: "Model weights downloaded by Hugging Face, Ollama and LM Studio. Projects that use them will download them again.",
            selectedByDefault: false,
            source: .paths([".cache/huggingface/hub", ".ollama/models", ".lmstudio/models"])),
        JunkRule(
            id: "mail-downloads", title: "Mail Downloads",
            detail: "Copies of attachments you opened from Mail. The originals stay in your mailbox.",
            selectedByDefault: false,
            source: .childrenOf(["Library/Containers/com.apple.mail/Data/Library/Mail Downloads"])),
        JunkRule(
            id: "ios-backups", title: "iPhone and iPad Backups",
            detail: "Local device backups made by Finder. Remove only backups of devices you no longer use.",
            selectedByDefault: false,
            source: .childrenOf(["Library/Application Support/MobileSync/Backup"])),
        JunkRule(
            id: "trash", title: "Trash",
            detail: "Items already in your Trash. Selecting them deletes them permanently, so nothing here is selected for you.",
            selectedByDefault: false,
            disposal: .deletePermanently,
            source: .childrenOf([".Trash"])),
    ]
}
