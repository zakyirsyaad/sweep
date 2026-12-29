import Foundation

public struct JunkScanner: Sendable {
    let rules: [JunkRule]
    let environment: ScanEnvironment

    public init(rules: [JunkRule] = JunkRules.all, environment: ScanEnvironment) {
        self.rules = rules
        self.environment = environment
    }

    /// Scans every rule concurrently and returns non-empty groups in rule order.
    /// Rules run in parallel, so `progress` reports how many have finished rather than which one is running.
    public func scan(progress: @escaping @Sendable (String) -> Void = { _ in }) async -> [CleanupGroup] {
        let environment = environment
        let total = rules.count
        progress("Checking \(total) categories")
        let results = await withTaskGroup(of: (Int, CleanupGroup?).self) { group in
            for (index, rule) in rules.enumerated() {
                group.addTask { (index, Self.scan(rule, environment: environment)) }
            }
            var collected: [(Int, CleanupGroup?)] = []
            for await result in group {
                collected.append(result)
                progress("Checked \(collected.count) of \(total) categories")
            }
            return collected
        }
        return results
            .sorted { $0.0 < $1.0 }
            .compactMap(\.1)
            .filter { !$0.items.isEmpty || $0.accessDenied }
    }

    static func scan(_ rule: JunkRule, environment: ScanEnvironment) -> CleanupGroup? {
        guard !Task.isCancelled else { return nil }
        let candidates = rule.candidates(in: environment)
        let measured = candidates.urls.map { (url: $0, size: SizeCalculator.measure($0)) }
        let items = measured
            .map { CleanupItem(url: $0.url, size: $0.size.bytes, isSelectedByDefault: rule.selectedByDefault) }
            .filter { $0.size > 0 }
            .sorted { $0.size > $1.size }
        return CleanupGroup(id: rule.id, title: rule.title, detail: rule.detail,
                            disposal: rule.disposal, items: items,
                            accessDenied: candidates.accessDenied || measured.contains(where: \.size.isIncomplete))
    }
}
