# Sweep

A native macOS cleanup utility: junk scan, app uninstaller with leftovers, large files, duplicates, background items, maintenance tasks and a folder-size lens.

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

The script adds the Swift Testing framework path that Command Line Tools leave out.

## Permissions

- **Full Disk Access** (System Settings > Privacy & Security) lets Sweep read the Trash, Mail downloads and other protected folders. Without it, those groups show as unreadable and a banner links to the setting.
- **Desktop, Documents and Downloads**: macOS asks the first time Large Files, Duplicates or Space Lens reads them.
- **Administrator password**: asked once per maintenance task that needs it. Sweep has no resident root helper.

## Layout

```
Sources/SweepCore/   scanners, rules, safety policy, remover (no UI)
Sources/Sweep/       SwiftUI app: models per module, views, theme
Tests/SweepCoreTests Swift Testing suites against temporary home folders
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
