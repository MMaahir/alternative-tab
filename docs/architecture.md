# Alternative Tab architecture

Alternative Tab is a macOS menu bar utility. Hold Cmd and press Tab to cycle through windows. Release Cmd to focus the selected window. Press Escape while the switcher is open to close it and keep the current focus.

## What each target does

- `SwitcherCore` owns the data and decisions. `WindowInfo` describes a window. `RecentList` tracks which windows were used most recently. `SwitcherSession` decides what happens during one interaction. `ShortcutConfig` selects the modifier key.
- `SwitcherMac` implements the interfaces, called ports, that Core defines. The keyboard event source listens for the shortcut. The window catalog lists eligible windows. The focus observer reports which window gained focus. The activator focuses a chosen window. The permission checker reads Accessibility trust and Screen Recording access and opens System Settings. The preview capture adapter streams small frames of on-screen windows with ScreenCaptureKit.
- `SwitcherUI` owns the floating panel and the window tiles. The panel leaves keyboard focus with the current app. The selected tile is highlighted. With previews on, each tile has a preview area above its icon and title.
- `AlternativeTab` creates the adapters, Core values, and panel. `AppDelegate` manages permissions, the menu, and the catalog refresh loop, and forwards shortcut events to `SwitcherInteraction`. The menu shows the current status and stores the shortcut preference in UserDefaults.
- `SwitcherInteraction` in the app target runs one Cmd+Tab interaction on the main actor. It owns the `SwitcherSession`, the 150 ms show delay, the recent window list, activation with rollback, Space-change handling, and preview start and stop. It reaches the panel, keyboard control, and show-delay scheduler through small protocols in the app target, and the activator through the Core port. Tests drive it with fakes.
- `SwitcherFakes` implements all five ports with in-memory data for tests and UI development. `SwitcherCoreTests` tests Core without macOS integrations.

The app depends on Mac, UI, and Core. Mac, UI, and Fakes each depend on Core. Tests depend on Core and Fakes. Swift Package Manager declares these dependencies for the compiler. Core uses Swift and Foundation only, so the same session logic can run with either real adapters or fakes.

## Window identity and order

Each open window has a `WindowID` that stays the same while the window exists. The catalog and focus observer must agree on its value. The activator uses that identifier to focus the same window. The Mac window adapters share responsibility for resolving IDs. The bundle identifier or process ID lets the UI look up the owning app's icon.

A focus event moves the window ID to the front, even if the catalog has yet to supply metadata. The next catalog snapshot updates metadata and preserves the order of IDs it contains. A window appears in the switcher once it has metadata. The list drops IDs absent from the snapshot and appends windows it sees for the first time in catalog order. The session uses its own snapshot, so a background refresh cannot move the selected row during an interaction.

The catalog matches CoreGraphics window IDs against standard Accessibility windows, including minimized windows. It reads the active Space on each display and assigns a badge to windows on inactive Spaces. If an app's Accessibility window list omits an inactive window, the catalog checks the app's main and focused windows and the cached elements. It searches for the remaining elements in short background passes. Searches that make no progress run less often. It refreshes per-app Accessibility metadata on a five-second interval or when window membership or visibility changes. If macOS lacks a private symbol for the expanded catalog, the adapter lists visible windows on the active Spaces.

At startup, the app starts the focus observer and seeds the recent list from the catalog's front-to-back snapshot before enabling the shortcut. It refreshes the catalog every second, when the active Space changes, and when focus moves to a window missing from the list. If a refresh is running, the app queues a single follow-up. After a successful refresh, it puts the last window reported by the focus observer first if the snapshot contains it. The app retains that ID even when the window is missing from a snapshot. A failed refresh keeps the existing list and reports the error in the menu.

On a Space change, `SwitcherInteraction` clears the session, hides the panel, and resets the keyboard interaction on the tap thread. It discards queued shortcut events and refresh results from before the change. The last list stays available while the app refreshes badges for the new Space.

## Session states

The session starts idle. Opening it with an empty list leaves it idle. Otherwise, it enters pending. The first forward Tab selects index 1, the previous window. Shift+Tab on open selects the last window. A one-window list selects index 0. Further Tab and Shift+Tab presses move forward or back and wrap at the ends.

```text
idle ------ open with windows ------> pending
pending --- delay elapsed ----------> showing   (show panel)
pending --- commit -----------------> idle      (activate selection)
showing --- commit -----------------> idle      (hide panel, activate selection)
pending --- cancel -----------------> idle
showing --- cancel -----------------> idle      (hide panel)
```

While pending, Tab changes the selection in memory. While showing, a selection change also updates the highlight. `SwitcherInteraction` starts the roughly 150 ms timer on entry to pending. On commit or cancel, it retires that timer so an old timeout cannot show a panel in a later session.

During a shortcut interaction, Left and Right send the same inputs as Shift+Tab and Tab. The panel tracks mouse movement while the current app retains keyboard focus. Hover selects a tile by index in the session snapshot. A click commits that index, and the app resets the keyboard interaction so releasing the modifier has no effect.

## One Cmd+Tab interaction

1. The keyboard adapter reads a lock-free flag before it consumes the first Cmd+Tab press. The app enables the flag when there is a current snapshot with at least one eligible window. When the flag is off, the chord passes through. When it is on, the adapter delivers `ShortcutEvent.open` on the main actor. Subsequent Tab presses produce `next` or `previous` while the configured modifier is held.
2. The app reads the recent window list from memory and passes it to `SwitcherSession.Input.open`. The session chooses the starting window and enters pending.
3. If the delay expires first, the app sends `showDelayElapsed`. The session returns `showPanel` with the snapshot and the current selection. The app passes both to the panel.
4. If Cmd is released before the delay, `commit` returns `activate` while the panel is still hidden. If the panel is showing, the app hides it before calling the activator. Escape sends `cancel` and leaves focus alone. If another keystroke or modifier change shows Cmd is already up, the adapter cancels the interaction. While the interaction is active, a watchdog checks the session's modifier flags every 250 ms so the adapter can cancel even if no more keystrokes arrive.
5. The app moves the chosen window to the front of the recent list before starting activation in a task. A second shortcut can use that order while macOS is still changing focus. If activation fails, the app restores the prior order with any refreshed window metadata. Cancellation, a newer activation, or a newer focus notification prevents that rollback. The activator restores a minimized target first. For an inactive Space, it asks WindowServer to front the exact window and waits for the Space to become active before raising the window through Accessibility and verifying focus.

## Performance rules

The CGEventTap callback sees every system-wide keystroke. Translate the keystroke, hand off the input, and return. Keep Accessibility calls, allocation-heavy work, and locks that could block out of the callback. Re-enable the tap on `kCGEventTapDisabledByTimeout` or `kCGEventTapDisabledByUserInput`.

Keep the eligible window list current through background refreshes and focus notifications. Opening the panel reads only in-memory data. An Accessibility query to a hung app can stall for seconds. Run cross-process window queries off the main actor and apply their results on it.

## Window previews

Previews need Screen Recording access. The capture adapter lives in `SwitcherMac/Previews`. `WindowPreviews` in the app target owns the frame cache and the capture session for each visible panel. It reaches the adapter through a small protocol, so tests can use a fake.

1. On `showPanel`, the app reads cached frames from memory and shows the panel. Tiles without a cached frame show the app icon in the preview area. If the last access check failed, the panel uses the icon and title layout.
2. After the panel is on screen, the app starts a capture session for up to 16 windows from the front of the snapshot. Windows on other Spaces and minimized windows are skipped and keep their cached frame or icon.
3. The adapter checks access off the main thread, then lists on-screen windows. It starts one ScreenCaptureKit stream per window at up to 5 frames per second and at most 400 by 240 pixels. It copies each frame and delivers it on the main actor. Unchanged windows send no new frames.
4. Each new frame updates its tile and the cache. The cache keeps the newest frame for up to 24 windows, about 10 MB at most. After each successful catalog snapshot, the app drops cached frames for windows that left the recent list. The panel does not need to open first.
5. On `hidePanel`, a session reset, or a Space change, the app stops every stream. Hiding the panel also removes its tiles, so a hidden panel holds no frames. Each panel session has a number. Frames from an earlier session are dropped, even if they arrive after a new panel opens. A stream that finishes starting after its session ended stops itself. If a window closes during capture, its stream ends and the tile keeps the last frame.

No capture runs while the panel is hidden. The cache only holds the last frames from earlier panel sessions, so a window's first preview appears a moment after the panel opens. Losing Accessibility or Screen Recording access empties the cache. Nothing is written to disk.

The app asks for Screen Recording once, the first time the shortcut starts working. After that, the menu offers `Allow Screen Recording for previews…`, which opens System Settings. The access check takes a few milliseconds, so it runs at launch and in the background each time the panel opens, never on the show path. While previews are on, the two-second permission timer also runs the check off the main thread. If access is gone, the app clears the cache, so the next panel shows icons.

## Window scope

The switcher lists standard windows on every Space and display in one recency list. It includes minimized windows and excludes apps hidden with Cmd+H. The panel opens on the display under the pointer. Tiles show window previews, app icons, and titles, with badges for minimized windows and inactive Spaces.

Cmd+Tab is the default shortcut. Option+Tab is the fallback if the system intercepts Cmd+Tab. Both modes use Shift to cycle backward.

## Accessibility and signing

The app runs outside the sandbox and needs Accessibility permission. The bundle uses `LSUIElement` to stay out of the Dock. If access is missing at launch, the app prompts once and checks for a grant every two seconds. The menu can also open Privacy & Security > Accessibility. Grant access to Alternative Tab itself. The app starts its integrations when the grant appears. If macOS reports that access is granted but the keyboard tap still fails to open, the menu offers a restart. Other tap startup failures offer Retry.

Changing the shortcut stops capture, clears the session, and hides the panel before capture restarts with the new modifier. If capture stops unexpectedly, the keyboard adapter notifies the app on the main actor. The app clears the session and show timer, hides the panel, and offers Retry under "Shortcut capture stopped." If Accessibility trust was revoked, the app returns to the permissions flow. Losing permission or quitting also stops window tracking.

Run `scripts/run.sh` to build the bundle, quit copies running from this checkout's bundle path, and open the fresh bundle at `build/Alternative Tab.app`. The bundle script stages, signs, and verifies the new bundle before replacing the existing one. By default, `scripts/bundle.sh` uses "Alternative Tab Local Signing" if available and signs ad hoc otherwise. Run `scripts/setup-signing.sh` once to create the identity. macOS can tie the Accessibility grant to the binary hash, so after a rebuild you may need to remove Alternative Tab from the Accessibility list and add it again.

If you already have a local code-signing identity, set `SIGN_IDENTITY` to its name or hash when running either script. Using the same identity and bundle identifier across builds gives macOS a stable signing requirement for recognizing the app after a rebuild.
