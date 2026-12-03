# Alternative Tab

Alternative Tab is a macOS menu bar app that replaces Cmd+Tab with a Windows-style window switcher. Built-in Cmd+Tab switches between apps, while Alternative Tab switches between individual windows across Spaces and displays in most-recently-used order.

The open-source [AltTab](https://github.com/lwouis/alt-tab-macos) app under GPL-3.0 inspired Alternative Tab, which implements the switcher from scratch with no copied code.

## Usage

Hold Cmd and press Tab to open the panel. After 150 ms, the panel displays each window with a live preview, its app icon, and its title. Badges mark minimized windows and windows on another Space.

- Press Tab to select the next window and Shift+Tab to select the previous one.
- Use Right and Left to move the selection, or move the pointer over a tile.
- Click a tile to focus its window and close the panel immediately.
- Release Cmd to focus the selected window. The switcher restores minimized windows and switches Spaces when needed.
- Press Escape to close the panel without changing focus.
- Release Cmd within 150 ms to switch to the previous window without opening the panel.

To leave macOS Cmd+Tab alone, click the menu bar icon and turn on `Use Option+Tab instead of Cmd+Tab`. Shift+Tab reverses direction in both modes.

To open Alternative Tab when you log in, turn on `Launch at login` in the same menu. The checkmark always shows the setting in System Settings > General > Login Items. If macOS asks for approval, turn the app on in that pane.

## Requirements

- macOS 26 or later
- Swift 6.4 toolchain

## Build and run

Build and launch a release bundle:

```sh
scripts/run.sh
```

`scripts/run.sh` builds `build/Alternative Tab.app`, quits any running copy, and opens the new bundle. Pass `--debug` to build and launch a debug bundle instead. To build the bundle without launching it, run `scripts/bundle.sh` or `scripts/bundle.sh --debug`.

Run `scripts/setup-signing.sh` once to create the Alternative Tab Local Signing identity in your login keychain. macOS may ask you to approve the change. Both build scripts use this identity automatically. Sign with it before granting Accessibility access so macOS can recognize the app across rebuilds.

Without the local identity, the scripts sign the app ad hoc. A rebuild can invalidate a grant for an ad-hoc build. If you already granted access to an ad-hoc build, remove Alternative Tab from System Settings > Privacy & Security > Accessibility and add it again after switching identities.

Set `SIGN_IDENTITY` to override automatic signing:

```sh
SIGN_IDENTITY="Your Signing Identity" scripts/run.sh
```

## Permissions

Alternative Tab needs Accessibility access to capture the global shortcut and to list and focus windows in other apps. If access is missing at launch, the app asks macOS to prompt for it and adds a menu item that opens System Settings > Privacy & Security > Accessibility.

If Alternative Tab keeps asking for Accessibility access while System Settings shows it as allowed, the entry belongs to an older build with a different signature. Run `tccutil reset Accessibility dev.local.alternative-tab` in Terminal, then relaunch Alternative Tab and grant access once.

Window previews need Screen Recording access. The app asks for it once, after the shortcut starts working. If you skip it, tiles show app icons and titles, and everything else works. To turn previews on later, choose `Allow Screen Recording for previews…` in the menu, turn on Alternative Tab in System Settings > Privacy & Security > Screen & System Audio Recording, and reopen the app if macOS asks.

If you build the app yourself and previews stop after a rebuild, run `tccutil reset ScreenCapture dev.local.alternative-tab` and grant access again.

Alternative Tab runs outside the App Sandbox and is not on the App Store.

## How it works

`SwitcherCore` owns the recent-window list and session state machine with Swift and Foundation only. `SwitcherMac` reads shortcuts through a `CGEventTap` and uses CoreGraphics and Accessibility to list windows, track focus changes, and activate the chosen window. `SwitcherMac` also captures window previews with ScreenCaptureKit while the panel is open. `SwitcherUI` draws the floating panel without taking keyboard focus. `AlternativeTab` connects those targets in an `LSUIElement` menu bar app and refreshes windows in the background so opening the panel reads only in-memory data.

Read [docs/architecture.md](docs/architecture.md) for the session state machine and window ordering rules.

## Development

Build all targets and run the test suites:

```sh
swift build
swift test
```

Check that all target imports match `Package.swift`:

```sh
swift build --explicit-target-dependency-import-check error
```

Preview the panel with sample windows without capturing shortcuts. Pass an optional positive item count to override the default of 3:

```sh
scripts/preview-panel.sh
scripts/preview-panel.sh 8
```

Inspect the macOS window adapters from the terminal with `window-probe`:

```sh
swift run window-probe list
swift run window-probe watch
swift run window-probe activate <window-id>
```

`list` prints eligible windows with their IDs, app names, and titles. `watch` streams focus change events. `activate` focuses the window with the given ID.

### Demo recording

Run `scripts/demo.sh` to record Cmd+Tab and save a screenshot of the open panel in `demos/`. Move the pointer to the main display and leave the keyboard and mouse alone until the script finishes.

Grant Accessibility and Screen & System Audio Recording to the app running the script. Allow it to control TextEdit if macOS asks. Grant Accessibility to `build/Alternative Tab.app` separately and select Cmd+Tab in its menu.

## Status

Alternative Tab lists standard windows across Spaces and displays, including minimized windows. Apps hidden with Cmd+H stay out of the list. If macOS lacks a private API needed for cross-Space support, the app lists visible windows on the active Spaces. Tiles show live window previews with Screen Recording access, plus app icons, titles, and Space or minimized badges. Without that access, tiles show icons and titles only.

## License

MIT. See [LICENSE](LICENSE).
