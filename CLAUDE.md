# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Sweep is a native macOS cleanup utility (SwiftUI, Swift 6 strict concurrency, macOS 14+, no third-party packages). `docs/ARCHITECTURE.md` describes each module and the features left out on purpose. `README.md` covers permissions and the reasons behind the visual design.

## Commands

```bash
./scripts/test.sh           # works with Xcode and with Command Line Tools
```

Filter by Swift type or function name, not by the `@Suite`/`@Test` display name. Arguments go to `swift test`:

```bash
./scripts/test.sh --filter SafetyPolicyTests
./scripts/test.sh --filter SafetyPolicyTests/rejectsDotDotEscape
```

Build and run the app:

```bash
CONFIG=debug ./scripts/bundle.sh    # omit CONFIG for release
open build/Sweep.app
```

`bundle.sh` generates `Info.plist` inline, so usage descriptions and bundle keys are edited there. Prefer the bundle to `swift run`: a bare binary has no bundle identifier, so notifications are skipped.

- `open --env SWEEP_APPEARANCE=light build/Sweep.app` (or `dark`) forces an appearance.
- `open --env SWEEP_TEST_RULES=/path/to/rule.yar build/Sweep.app` adds a YARA rule to the real-time check only, to test detection without malware.

YARA (`brew install yara`) is needed for malware scanning. Without it, the tests that run YARA are skipped, not failed. No linter or formatter is configured.

## Architecture

`Sources/SweepCore` holds all scanning, rules, system readings and removal, with no UI. `Sources/Sweep` is the SwiftUI app. `Tests/SweepTests` covers the models; most logic worth testing belongs in `SweepCore`.

### Removal goes through one gate

Scanners only suggest. `Remover` runs `SafetyPolicy` on every item before touching it, so a scanner bug cannot reach protected data. Never remove user files with `FileManager` directly.

- Scanners look in more places than the policy allows removal from. For example, `MalwareScanner` covers `/private/tmp` and `/Library`, where removal is refused and reported as a `RemovalFailure`.
- `SafetyPolicy` compares lowercased paths with parent symlinks resolved. Anything added to its lists needs the same treatment. Test whether a path is inside a folder with `PathContainment`, not `hasPrefix`, which misses names that start with a combining character.
- `Disposal.deletePermanently` is only valid inside `~/.Trash`. Everything else is moved to the Trash.
- `RemovalReport` keeps `freedBytes` and `trashedBytes` separate. The UI must not claim that trashed bytes were freed.
- `Uninstaller` removes leftovers only after the app itself was removed.
- `Remover.remove` does not unload launch agents. Use `removeStoppingAgents` for anything that may include a file in `~/Library/LaunchAgents`.
- The policy refuses files inside an app. Map a finding to `AppBundle.removalTarget(for:)` before offering it for removal.

### Results never overstate what was checked

An empty result must not be mistaken for a clean one. `CleanupGroup.accessDenied` marks unreadable locations and `CleanupGroup.problem` marks failed or incomplete checks. Scanners keep such groups even when they have no items. `YaraEngine` throws when rules fail to compile or a scan times out. Pass these failures on; do not turn them into an empty list.

`CleanupItem.isSelectedByDefault` follows the same caution: anything costly to rebuild, or matched with less than certainty, is listed unselected.

### Scan, review, remove

System Junk, Large Files, Duplicates and Malware share one flow. A scanner returns `[CleanupGroup]`, and `CleanupSession` runs it, holds the selection and removes through `Remover`. A new module of this kind needs a scanner closure, not a new model. The other modules have their own `@MainActor @Observable` model.

`AppModel` owns every model and is shared by the main window and the menu bar panel. To add a module:

1. Add a `Module` case (title, symbol, section) and its model in `Sources/Sweep/Models/AppModel.swift`.
2. Add its view to the `detail` switch in `Sources/Sweep/Views/RootView.swift`.

To add a junk category, add a `JunkRule` to `JunkRules.all`.

### Conventions that span files

- Core types take their paths as init parameters, and several have a `standard(home:)` factory with the real locations. File tests inject a `TempHome` so they never change the real home folder.
- Long loops in `SweepCore` check `Task.isCancelled`.
- Child processes go through `ProcessRunner`, which handles pipe draining, timeouts and cancellation.
- `MaintenanceTask` commands can run with administrator rights through `osascript`. They must stay constants, never built from input.
- The real-time check is one worker draining `RealtimeScanQueue`, so only one real-time scan runs at a time.
- `SystemStatsModel` samples only while a view shows it. Per-process readings run only while a detail page is open.

### UI constraints

- `Theme.reclaimFill` and `Theme.reclaimText` (green) are for reclaimable space, primary actions and successful results. Charts use `SeriesColor`. Use `Theme.warningText` instead of system orange, which fails contrast on white.
- In the main window, use `.fixedSize(horizontal: false, vertical: true)` on `Text` only inside a `ScrollView` or `List`. Elsewhere in the `NavigationSplitView` detail column it collapses the sidebar on macOS 27.
