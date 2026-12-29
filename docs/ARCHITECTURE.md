# How Sweep works

Sweep is two targets. `SweepCore` holds every scanner, rule, reader and the removal gate, with no UI. `Sweep` is the SwiftUI app: one model per module, views, and the menu bar panel. Both build under Swift 6 strict concurrency.

## Modules

| Module | Core types | How it works |
|---|---|---|
| System Junk | `JunkRule`, `JunkRules`, `JunkScanner` | 11 declarative rules written from Apple's folder conventions, scanned in parallel. Costly-to-rebuild data (Xcode archives, iPhone backups, local AI models, package caches) and the Trash are listed but never preselected. Caches of running apps, matched by bundle ID and by name, and a list of stateful caches are skipped. |
| Uninstaller | `AppCatalog`, `LeftoverFinder`, `Uninstaller` | Every copy of an app is listed, including those in vendor folders. Exact bundle-ID matches across `~/Library` are preselected. Helper-named files (`<id>.helper.plist`) are listed unselected. Files that belong to another installed app (`<id>.ce`, a beta channel) or share its display name are dropped. When a second copy of the app is installed, no leftovers are offered. Agents are stopped and leftovers removed only after the app itself was. |
| Large Files, Duplicates | `LargeFileFinder`, `DuplicateFinder` | Duplicates narrow by size, then a 64 KB prefix hash, then full SHA-256; unreadable files never match, hardlinks count once and APFS clones are left out because removing one frees nothing. Only extra copies in the original's own folder are preselected, and selecting a whole group leaves the oldest copy out. Folders that could not be read are named. |
| Malware | `MalwareScanner`, `YaraEngine`, `CodeSignature` | YARA 4.6 (Homebrew) with Apple's own XProtect rules over Downloads, Desktop, Applications, launch agents and daemons, Application Support, `/Users/Shared` and `/tmp`. Files over 100 MB are skipped. Background items that run a script, or whose program is unsigned, signed ad hoc or has a broken signature, are listed for review. A match inside an app offers the whole app. A missing engine, a YARA crash, rules that fail to load, or files and folders that could not be read are reported, never shown as a clean result. |
| Real-time file check | `FileMonitor`, `RealtimeScanQueue` | FSEvents on 8 folders. A queue collapses files into their `.app` bundle, waits until a file is quiet (at most 60 seconds), skips unchanged files, retries failures up to three times and caps the backlog; one worker runs one scan at a time. It observes and cannot block a file from opening: that needs Apple's Endpoint Security entitlement. macOS's own XProtect still blocks at launch. |
| Background Items | `LaunchItemScanner`, `LaunchItemRemover` | Reads the three launchd folders plus the agents and login items inside installed apps. It cannot tell which of the latter are switched on. Flags agents whose program is missing. Only the user's own agents are removable (unload, then Trash). |
| Maintenance | `MaintenanceTask`, `MaintenanceRunner` | Fixed commands, some run through `osascript … with administrator privileges`: one password prompt per task and no resident root helper. |
| Space Lens | `SpaceLens` | One folder level at a time, hardlinks and the `/System/Volumes/Data` mirror counted once, partly unreadable folders marked, 8 measurements in parallel, shown as ranked bars. |
| Menu bar | `SystemStatsModel`, `ProcessUsage`, `DeviceDetails` | Memory pressure, breakdown and swap; CPU load and split; battery condition, cycles and power flow; disk space; top apps by memory and CPU with helpers grouped under their app. No CPU temperature: macOS has no public API for it. |

## Removal safety

Every removal goes through `SafetyPolicy`, then `Remover`.

- Paths are lowercased (APFS is case-insensitive) with symlinks in the parent resolved first.
- Off limits: the home folder's top-level folders themselves; Keychains, iCloud Drive, CloudStorage, Mail, Messages, Photos, Notes, Reminders, Safari, Calendars, Contacts, browser profiles, and credential and shell files such as `.ssh`, `.aws` and `.zshrc`, at any depth; anything outside home except a whole `.app` in an applications folder and files inside `/Users/Shared`.
- A folder that contains a protected location or a personal library (Photos, Music, TV, iMovie, Final Cut Pro, Photo Booth) is refused too, and so is one Sweep cannot look through. When a protected location is a symlink, the files it points at are protected as well. A library already in the Trash can be deleted from there.
- Ordinary documents are not protected: Large Files, Duplicates and Space Lens can move them to the Trash.
- A user launch agent is stopped before its file goes to the Trash, whichever screen removes it. If launchd does not confirm that it stopped, `RemovalReport.stillRunning` names it and the screen says its program may still be running.
- Before a duplicate is removed, a copy that stays is read again to confirm it still has the same contents.
- Moving to the Trash is the default. Permanent deletion is refused outside `~/.Trash`.
- Reports distinguish bytes freed from bytes moved to the Trash, so the UI never claims space came back when it did not.

## Not built

- Browser privacy cleanup (history, cookies, saved passwords): destructive and browser-specific.
- App updates: needs an online version catalog.
- Cloud and email cleanup: needs OAuth apps registered with each provider.
- System-level leftovers in `/Library/LaunchDaemons` and `/Library/PrivilegedHelperTools`: they need root, so Sweep shows them for review only.

## Verification

- `./scripts/test.sh` runs the Swift Testing suites against temporary home folders, with a stand-in for the Trash. They cover the safety policy (case variants, credentials, symlink escapes, permanent deletion outside the Trash), leftover matching, duplicates, a real YARA scan, XProtect rules compiling, rule failures reported as failures, forged YARA output, FIFOs, process timeouts and cancellation, the real-time queue, the FSEvents monitor, live memory, CPU and disk readings, and the app's models.
- Two independent code reviews of the first version; their high and medium findings are fixed with regression tests.
- Manual click-through of the first version in both appearances, including a 300-file burst in which at most one YARA process ran and the marked file was found.

## A SwiftUI layout bug worth knowing

On macOS 27, a `Text` with `.fixedSize(horizontal: false, vertical: true)` outside a scroll view in a `NavigationSplitView` detail column collapses the sidebar: its rows are laid out a few points tall and the detail is pushed under the toolbar. While the split view negotiates column widths it proposes a very narrow width, the fixed-size text answers with a very tall height, and the window shrinks everything else to fit. Text inside a `ScrollView` or `List` is safe. Found by bisection and confirmed by removing `fixedSize` from one view.
