# Cmd+Tab takeover spike

Use **Option+Tab with an active session event tap** as the default. It delivered all five actions on this Mac with posted events and required no change to native hotkey state. Offer **Cmd+Tab as an opt-in** only after the physical-key test passes. The candidate for Cmd+Tab is the same session tap with both native bindings disabled during the app's lifetime. Tap creation alone says nothing about whether the Dock shows its switcher.

## What runs on this Mac

Test host was macOS **26.6.2**, build **25G83**, Darwin **25.6.0**, arm64. The bundled executable built with Swift 6.4.2, passed strict ad-hoc signature verification, and ran as UID 501. Both the active session and HID taps reported ready. Apple's current SDK header and public documentation say HID placement requires root. The successful creation and synthetic delivery here are observations on this build, so the session tap remains the supported default. [Apple's CGEventTapCreate documentation](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate%28tap%3Aplace%3Aoptions%3Aeventsofinterest%3Acallback%3Auserinfo%3A%29?changes=l_7&language=objc)

| Test | Result |
| --- | --- |
| In-process synthetic `CGEvent` inputs | Both modes reported the expected actions and consumption decisions. The test also covered shifted open, repeats, a key-up after commit or cancel, unrelated chords, and clearing interrupted state. |
| Events posted at `.cghidEventTap` | Option+Tab with the session tap, and Cmd+Tab with the private API plus either tap location, logged `open → next → previous → commit → open → cancel`. The test established delivery to the active callback and action recognition. |
| Cmd+Tab posted with native bindings enabled | Both tap-only modes logged `open` and `cancel` for a posted Cmd+Tab then Escape. The enabled bits stayed untouched. The result establishes callback delivery. |
| Normal timed exit, SIGINT and SIGTERM | The spike exited cleanly and restored both native bindings in each case. |
| SIGKILL | A separate process found both bindings still disabled after the spike died. `--restore` read the saved state and put both back to enabled. |
| Physical keyboard and Dock behavior | Pending. Compare the session and HID tap-only modes against private mode using the checklist. |

The spike never sends synthetics during a regular run. Posted-event results do not establish physical delivery or whether the Dock shows its switcher. The permission-grant flow and tap-disabled notifications also need separate testing.

## Why swallowing may be insufficient

Use `CGEvent.tapCreate` with `.cgSessionEventTap`, `.headInsertEventTap`, `.defaultTap`, and a mask covering `.keyDown`, `.keyUp`, and `.flagsChanged`. Return `nil` for consumed key events and pass through the original event otherwise. A head insert is the front of the tap list at that location. The Dock's symbolic-hotkey handling has no public ordering guarantee relative to third-party taps. [Apple's tap creation documentation](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate%28tap%3Aplace%3Aoptions%3Aeventsofinterest%3Acallback%3Auserinfo%3A%29?changes=l_7&language=objc) · [Apple's tap callback contract](https://developer.apple.com/documentation/coregraphics/cgeventtapcallback?language=objc)

AltTab's GPL-3.0 source says the Dock matches the two Cmd+Tab variants in WindowServer before its Carbon hotkeys can match. AltTab disables the symbolic bindings, uses `RegisterEventHotKey` for global shortcut registration, and observes modifier changes with a passive session tap. It also has a separate active HID tap that it enables while handling Escape to avoid a macOS 26 Game Overlay conflict. That explains why a successful tap callback alone is weak evidence of takeover. The implementations in this spike were written independently. [AltTab symbolic-hotkey mapping](https://github.com/lwouis/alt-tab-macos/blob/950c1a4e749aef53637bf2833b4a09328cdbce8e/src/macos/api-wrappers/CGSSymbolicHotKey.swift) · [AltTab keyboard input source](https://github.com/lwouis/alt-tab-macos/blob/950c1a4e749aef53637bf2833b4a09328cdbce8e/src/events/KeyboardEvents.swift)

## Native bindings and recovery

`--inspect` used `CGSGetSymbolicHotKeyValue` and `CGSIsSymbolicHotKeyEnabled` on this host. The live bindings matched AltTab's IDs.

| ID | Native chord | Virtual key code | Modifier mask | Initial state |
| --- | --- | --- | --- | --- |
| `1` | Cmd+Tab | `48` | `0x100000` | enabled |
| `2` | Cmd+Shift+Tab | `48` | `0x120000` | enabled |

The spike resolves the private CoreGraphics/SkyLight entry points from CoreGraphics with `dlopen` and `dlsym`. The setter has the observed ABI `CGError CGSSetSymbolicHotKeyEnabled(int32_t id, bool enabled)`. The enabled getter returns a C `bool`. The value getter returns a `CGError` and writes the character, key code and modifier fields through three 32-bit pointers. These symbols and IDs can change across macOS versions. [AltTab setter declaration and persistence note](https://github.com/lwouis/alt-tab-macos/blob/950c1a4e749aef53637bf2833b4a09328cdbce8e/src/macos/api-wrappers/SkyLight.framework.swift#L87) · [Mousecape's reverse-engineered getter declarations](https://github.com/alexzielenski/Mousecape/blob/master/Mousecape/mousecloak/CGSInternal/CGSHotKeys.h#L118)

Private mode acquires a process lock, creates an active tap, checks Accessibility, and verifies both live mappings before a write. It saves both original enabled bits in `hotkey-restore.json` before disabling either ID, then reads each bit back. It restores the saved bits on partial startup failure, normal shutdown, SIGINT or SIGTERM. If it dies before cleanup, run `./run.sh --restore` from this folder. The restoration file remains until both bits match the originals. A SIGKILL or crash can leave Cmd+Tab disabled for the session. The spike's SIGKILL test established persistence across process exit. Persistence across logout or reboot was outside this test. Other tools can also alter the global state, so quit competing switchers before testing.

## Permissions and the production adapter

- Ask for **Accessibility** for active interception and window operations. Use `AXIsProcessTrustedWithOptions` for the user-initiated prompt, and relaunch after granting it. **Input Monitoring** controls observation. `CGPreflightListenEventAccess()` reports listening access and `CGRequestListenEventAccess()` requests it when needed. Input Monitoring alone should not be treated as permission to suppress events. Both preflights were already true on this Mac, so the spike did not isolate whether this build also needs a separate Input Monitoring grant when Accessibility is present. [Apple Developer Technical Support on event monitoring](https://developer.apple.com/forums/thread/857997) · [Apple's Accessibility settings](https://support.apple.com/guide/mac-help/mh43185/mac) · [Apple's Input Monitoring settings](https://support.apple.com/guide/mac-help/mchl4cedafb6/mac)
- Keep the app at a stable path. `run.sh` keeps the signed bundle until the sources change. This ad-hoc signature's designated requirement uses the code hash, so a rebuilt binary may prompt again. Use a stable signing identity for repeated production updates. [Apple's macOS code-signing note](https://developer.apple.com/library/archive/technotes/tn2206/)
- Keep `KeyboardTap` on a run loop that stays responsive during window discovery or UI updates. Match Tab and Escape by virtual key code and use the event's own flags. Consume the matching key-up even if the modifier changes first. Let modifier flags and unrelated events through. Commit on release of the last active Command or Option key. Escape cancels, and the eventual modifier release should produce no action. The spike ignores auto-repeat by design.
- On `kCGEventTapDisabledByTimeout` or `kCGEventTapDisabledByUserInput`, cancel any open session, clear local key tracking, and call `CGEventTapEnable`. Check `CGEventTapIsEnabled`. If the tap cannot recover or permission is lost, release the native hotkey override so the system switcher can resume. Route typed actions to the switcher off the tap callback. Keep Accessibility calls, window queries, logging I/O, and UI work off that path. [Apple's tap re-enable documentation](https://developer.apple.com/documentation/coregraphics/cgevent/tapenable%28tap%3Aenable%3A%29)
