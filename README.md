# Sweep

A native macOS cleanup utility: junk scan, app uninstaller with leftovers, large files, duplicates, background items, maintenance tasks and a folder-size lens. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how it works and what it leaves out.

Sweep moves removed items to the Trash. The only permanent deletion is emptying items that are already in the Trash, and the confirmation dialog says so.

## Build and run

Requires macOS 14 or later and Swift 6 (Command Line Tools are enough; Xcode is not needed).

```bash
./scripts/bundle.sh
```

```bash
open build/Sweep.app
```

`bundle.sh` builds a release binary, wraps it in `build/Sweep.app` and signs it ad hoc. `CONFIG=debug ./scripts/bundle.sh` builds faster for iteration.

To check the other appearance without changing the system setting:

```bash
open --env SWEEP_APPEARANCE=light build/Sweep.app
```

## Tests

```bash
./scripts/test.sh
```

The script works with Xcode and with Command Line Tools. For the latter it adds the Swift Testing framework path that they leave out. The tests that run YARA are skipped when it is not installed. GitHub Actions runs the same script (`.github/workflows/ci.yml`).

## Malware checks

Install YARA once:

```bash
brew install yara
```

Sweep has no signatures of its own. It scans with Apple's XProtect rules, the ones macOS already ships. **Scan for Malware** checks the usual drop and persistence locations. The **real-time file check** watches Downloads, Desktop, both Applications folders, the LaunchAgents and LaunchDaemons folders and `/Users/Shared`, and checks new and changed files a few seconds after they stop changing. Files over 100 MB, files that keep failing and files dropped in a very large burst are not checked, and the Protection page says so. A detection inside an app removes the whole app. It cannot stop a file from opening; macOS's own XProtect does that at launch.

To test detection without real malware:

```bash
open --env SWEEP_TEST_RULES=/path/to/test-rule.yar build/Sweep.app
```

## Menu bar

Sweep adds a drive icon to the menu bar. Its panel shows malware protection status, free disk space (with a junk scan), memory pressure (with **Free Up**, which runs `purge` and asks for your password), battery and CPU load. Each warning in the health line comes from a fixed threshold: under 10% disk free, memory pressure of 80% or more, battery at 20% or less on battery power, a detection, or the real-time check being off. There is no CPU temperature: macOS has no public API for it. It never removes anything by itself. Closing the main window keeps Sweep running in the menu bar; **Quit Sweep** in the panel exits it.

The arrow on each card opens its detail page:

- **Memory**: available memory, a breakdown into app, wired and compressed memory, pressure with advice, swap used, and the apps using the most memory (helpers counted with their app), each with **Quit**.
- **CPU**: load split into apps and macOS, load averages, performance and efficiency cores, uptime, and the apps using the most CPU.
- **Battery**: condition and maximum capacity (from System Information), charge cycles, adapter wattage, and the power flowing in or out. When a weak adapter cannot keep up, it says so instead of showing "Charging".
- **Disk**: used, purgeable and free space, and links to System Junk, Large Files and Space Lens.

**Quit** asks the app to quit normally, so it can still ask to save documents. Finder, the Dock and Sweep itself are never offered.

**Open Sweep at Login** in the panel registers Sweep as a login item. macOS may ask you to approve it in System Settings > General > Login Items.

## Permissions

- **Full Disk Access** (System Settings > Privacy & Security) lets Sweep read the Trash, Mail downloads and other protected folders. Without it, those groups show as unreadable and a banner links to the setting. A few system folders stay unreadable even with it, and results say when something was not checked.
- **Desktop, Documents and Downloads**: macOS asks the first time Large Files, Duplicates or Space Lens reads them.
- **Administrator password**: asked once per maintenance task that needs it. Sweep has no resident root helper, so it cannot remove apps that were installed for all users by an installer: drag those to the Trash in Finder.

## Layout

```
Sources/SweepCore/   scanners, rules, safety policy, remover (no UI)
Sources/Sweep/       SwiftUI app: models per module, views, theme
Tests/SweepCoreTests Swift Testing suites against temporary home folders
Tests/SweepTests     tests for the app's models
scripts/             bundle.sh, test.sh
```

## Design notes

Draft without direction: no brand guide was supplied, so the visual design uses honest defaults (ENERGY 1 / RHYTHM 1 / MOTION 1) on top of macOS conventions. "Sweep" is a placeholder name and there is no app icon yet.

| Decision | Reason |
|---|---|
| System font, semantic colors, sidebar navigation | A Mac utility should behave like the system it maintains. |
| One accent, green `#2F6B3F` | Marks space you get back: the primary action and the reclaimable segment of the disk bar. Nothing else uses it. White on it is 6.37:1. |
| Text accent `#2F6B3F` light / `#7CC08E` dark | 6.37:1 and 7.77:1 against the window background. |
| Warning text `#9A4F00` light / `#FFB04A` dark | System orange is 2.2:1 on white, which fails. These are 5.54:1 and 8.45:1. |
| Capacity bar motif | Used, reclaimable and free on one line, in the sidebar and in Smart Care. Reclaimable has a 6 pt minimum so a 1 GB cleanup on a 250 GB disk is still visible. |
| Monospaced digits for sizes | Size columns align and the headline number does not jitter while it updates. |
| Ranked bars in Space Lens | Bar lengths compare sizes more accurately than bubble areas, and rows stay keyboard-selectable. |
| Nothing preselected in Large Files | A large file is only junk if the user says so. |
| SF Symbols per module | Each glyph names the job: stethoscope for the checkup, folder-minus for junk, app-x for the uninstaller. |
