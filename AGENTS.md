# Working on Alternative Tab

Read [the architecture guide](docs/architecture.md) before changing a target. It defines how shortcut events, window snapshots, and session effects move through the app.

## Dependencies and ownership

Dependencies point toward `SwitcherCore`. Declare them in `Package.swift` so Swift Package Manager gives the compiler the target graph. Run `swift build --explicit-target-dependency-import-check error` to enforce declared target imports. `SwitcherCore` uses Swift and Foundation only. Keep AppKit, ApplicationServices, CoreGraphics, and SwiftUI imports out of Core.

Edit only the paths for your workstream unless explicitly told otherwise.

| Workstream | Paths |
| --- | --- |
| Core | `Sources/SwitcherCore/`, `Tests/SwitcherCoreTests/`, `Sources/SwitcherFakes/` |
| Keyboard adapter | `Sources/SwitcherMac/Keyboard/` |
| Window adapters | `Sources/SwitcherMac/Windows/` |
| Panel and rows | `Sources/SwitcherUI/` |
| Switcher interaction (session, show delay, activation, previews) | `Sources/AlternativeTab/SwitcherInteraction.swift`, `Sources/AlternativeTab/RecentWindows.swift`, `Sources/AlternativeTab/WindowPreviews.swift`, `Tests/AlternativeTabTests/` |
| App wiring, menu and permissions | `Sources/AlternativeTab/` (other files), `Sources/SwitcherMac/Permissions/` |

Change the public contracts in `SwitcherCore` only on explicit instruction. Add or update tests for changes to Core behavior.

## Performance

- The CGEventTap callback runs on every system-wide keystroke. Translate the keystroke, hand off the input, and return. Keep Accessibility calls, allocation-heavy work, and locks that could block out of the callback. Re-enable the tap on `kCGEventTapDisabledByTimeout` or `kCGEventTapDisabledByUserInput`.
- Maintain the recent-window list through background refreshes and focus notifications. The panel-opening path reads only in-memory data. Never query other apps through Accessibility on that path. A cross-process Accessibility call can stall for seconds if the other app hangs.

## Verification

Run `swift build` and `swift test`. Both must pass before you report completion. Run `scripts/bundle.sh` to build and sign the release app. Use `scripts/bundle.sh --debug` for a debug bundle.

For changes involving keys, permissions, or window focus, include manual verification steps for the owner in your final report.

## Comments, docs, and references

Use short sentences and plain language. Cut filler and avoid em dashes.

The open-source AltTab project uses the GPL-3.0 license. You may read it to learn techniques. Do not copy its code. [AltTab source](https://github.com/lwouis/alt-tab-macos)
