# How Sweep works

Sweep is two targets. `SweepCore` holds every scanner, rule, reader and the removal gate, with no UI. `Sweep` is the SwiftUI app: one model per module, views, and the menu bar panel. Both build under Swift 6 strict concurrency.

## Modules

| Module | Core types | How it works |
|---|---|---|
| System Junk | `JunkRule`, `JunkRules`, `JunkScanner` | 11 declarative rules written from Apple's folder conventions, scanned in parallel. Costly-to-rebuild data (Xcode archives, iPhone backups, local AI models, package caches) is listed but never preselected. Caches of running apps and a list of stateful caches are skipped. |
| Uninstaller | `AppCatalog`, `LeftoverFinder`, `Uninstaller` | Exact bundle-ID matches across `~/Library` are preselected. Helper-named files (`<id>.helper.plist`) are listed unselected. Files that belong to another installed app (`<id>.ce`, a beta channel) or share its display name are dropped. Leftovers are only removed after the app itself was. |
| Large Files, Duplicates | `LargeFileFinder`, `DuplicateFinder` | Duplicates narrow by size, then a 64 KB prefix hash, then full SHA-256; unreadable files never match and hardlinks count once. Only extra copies in the original's own folder are preselected. |
| Malware | `MalwareScanner`, `YaraEngine`, `CodeSignature` | YARA 4.6 (Homebrew) with Apple's own XProtect rules over Downloads, Desktop, Applications, launch agents and daemons, Application Support, `/Users/Shared` and `/tmp`. Files over 100 MB are skipped. Background items whose program is unsigned or has a broken signature are listed for review. A missing engine, rules that fail to load, or unscanned locations are reported, never shown as a clean result. |
| Real-time file check | `FileMonitor`, `RealtimeScanQueue` | FSEvents on 8 folders. A queue collapses files into their `.app` bundle, waits until a file is quiet, skips unchanged files and caps the backlog; one worker runs one scan at a time. It observes and cannot block a file from opening: that needs Apple's Endpoint Security entitlement. macOS's own XProtect still blocks at launch. |
| Background Items | `LaunchItemScanner`, `LaunchItemRemover` | Flags agents whose program is missing. Only the user's own agents are removable (unload, then Trash). |
| Maintenance | `MaintenanceTask`, `MaintenanceRunner` | Fixed commands, some run through `osascript … with administrator privileges`: one password prompt per task and no resident root helper. |
| Space Lens | `SpaceLens` | One folder level at a time, 8 measurements in parallel, shown as ranked bars. |
| Menu bar | `SystemStatsModel`, `ProcessUsage`, `DeviceDetails` | Memory pressure, breakdown and swap; CPU load and split; battery condition, cycles and power flow; disk space; top apps by memory and CPU with helpers grouped under their app. No CPU temperature: macOS has no public API for it. |

## Removal safety

Every removal goes through `SafetyPolicy`, then `Remover`.

- Paths are lowercased (APFS is case-insensitive) with symlinks in the parent resolved first.
- Off limits: the home folder's top-level folders themselves; Keychains, iCloud Drive, CloudStorage, Mail, Messages, Photos, Safari, Calendars, Contacts, `.ssh` and `.gnupg` at any depth; Photos libraries; anything outside home except a whole top-level `.app` and files inside `/Users/Shared`.
- Moving to the Trash is the default. Permanent deletion is refused outside `~/.Trash`.
- Reports distinguish bytes freed from bytes moved to the Trash, so the UI never claims space came back when it did not.

## Not built

- Browser privacy cleanup (history, cookies, saved passwords): destructive and browser-specific.
- App updates: needs an online version catalog.
- Cloud and email cleanup: needs OAuth apps registered with each provider.
- System-level leftovers in `/Library/LaunchDaemons` and `/Library/PrivilegedHelperTools`: they need root, so Sweep shows them for review only.

## Verification

- `./scripts/test.sh` runs 67 Swift Testing tests in 15 suites against temporary home folders. They cover the safety policy (case variants, credentials, symlink escapes, permanent deletion outside the Trash), leftover matching, duplicates, a real YARA scan, XProtect rules compiling, rule failures reported as failures, forged YARA output, FIFOs, process timeouts and cancellation, the real-time queue, the FSEvents monitor, and live memory, CPU and disk readings.
- Two independent code reviews; their high and medium findings are fixed with regression tests.
- Manual click-through of the bundled app in both appearances, including a 300-file burst in which at most one YARA process ran and the marked file was found.

## A SwiftUI layout bug worth knowing

On macOS 27, a `Text` with `.fixedSize(horizontal: false, vertical: true)` outside a scroll view in a `NavigationSplitView` detail column collapses the sidebar: its rows are laid out a few points tall and the detail is pushed under the toolbar. While the split view negotiates column widths it proposes a very narrow width, the fixed-size text answers with a very tall height, and the window shrinks everything else to fit. Text inside a `ScrollView` or `List` is safe. Found by bisection and confirmed by removing `fixedSize` from one view.
