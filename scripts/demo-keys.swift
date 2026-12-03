import AppKit
import ApplicationServices

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
        return nil
    }
    return value as? T
}

func children(_ element: AXUIElement) -> [AXUIElement] {
    attribute(element, kAXChildrenAttribute) ?? []
}

let command: CGKeyCode = 55
let tab: CGKeyCode = 48
let shift: CGKeyCode = 56
let escape: CGKeyCode = 53
let commandFlags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | UInt64(NX_DEVICELCMDKEYMASK))
let shiftFlags = CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | UInt64(NX_DEVICELSHIFTKEYMASK))

let eventSource = CGEventSource(stateID: .combinedSessionState)

func post(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
    guard let event = CGEvent(keyboardEventSource: eventSource,
                              virtualKey: key, keyDown: down) else {
        fail("Could not create a keyboard event.")
    }
    if key == command || key == shift {
        event.type = .flagsChanged
    }
    event.flags = flags
    event.post(tap: .cghidEventTap)
}

func tap(_ key: CGKeyCode, flags: CGEventFlags = commandFlags) {
    post(key, down: true, flags: flags)
    Thread.sleep(forTimeInterval: 0.02)
    post(key, down: false, flags: flags)
}

func waitBriefly() {
    Thread.sleep(forTimeInterval: 0.1)
}

func preflight() {
    var missing = false
    if !AXIsProcessTrusted() || !CGPreflightPostEventAccess() {
        print("System Settings > Privacy & Security > Accessibility: enable the app running this script.")
        missing = true
    }
    if !CGPreflightScreenCaptureAccess() {
        print("System Settings > Privacy & Security > Screen & System Audio Recording: enable the app running this script.")
        missing = true
    }
    if missing {
        fail("Quit and reopen that app, then rerun scripts/demo.sh.")
    }
    print("Accessibility and Screen Recording are available to the script.")
}

func waitForShortcut(in app: () -> NSRunningApplication?) {
    let deadline = ContinuousClock.now + .seconds(10)
    var status: String?
    repeat {
        if let running = app(), running.isFinishedLaunching {
            let root = AXUIElementCreateApplication(running.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 1)
            if let bar: AXUIElement = attribute(root, "AXExtrasMenuBar"),
               let item = children(bar).first,
               let menu = children(item).first,
               let line = children(menu).first {
                status = attribute(line, kAXTitleAttribute)
                switch status {
                case "Active: Cmd+Tab":
                    print("Alternative Tab is ready for Cmd+Tab.")
                    return
                case "Needs Accessibility access":
                    fail("Alternative Tab needs Accessibility. Enable build/Alternative Tab.app in System Settings > Privacy & Security > Accessibility, then rerun scripts/demo.sh.")
                case "Active: Option+Tab":
                    fail("Turn off “Use Option+Tab instead of Cmd+Tab” in the Alternative Tab menu, then rerun scripts/demo.sh.")
                default:
                    break
                }
            }
        }
        waitBriefly()
    } while ContinuousClock.now < deadline
    fail("Alternative Tab did not become ready. Check its menu bar status. \(status ?? "")")
}

let operation = CommandLine.arguments[1]
switch operation {
case "preflight":
    preflight()
case "quit-copies", "ready", "panel-visible", "quit":
    let url = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
    let bundleID = Bundle(url: url)!.bundleIdentifier!
    func copies() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { !$0.isTerminated }
    }
    func app() -> NSRunningApplication? {
        copies().first { $0.bundleURL?.resolvingSymlinksInPath().path == url.path }
    }
    switch operation {
    case "quit-copies", "quit":
        let running = operation == "quit-copies" ? copies() : copies().filter {
            $0.bundleURL?.resolvingSymlinksInPath().path == url.path
        }
        let restoreFile: FileHandle?
        if operation == "quit-copies" {
            let restoreURL = URL(fileURLWithPath: CommandLine.arguments[3])
            try Data().write(to: restoreURL)
            restoreFile = try FileHandle(forWritingTo: restoreURL)
        } else {
            restoreFile = nil
        }
        var pending = running.map { copy in
            let path = copy.bundleURL?.resolvingSymlinksInPath().path
            return (copy: copy, path: copy.terminate() ? path : nil)
        }
        var recordedPaths = Set<String>()
        let deadline = ContinuousClock.now + .seconds(3)
        while !pending.isEmpty {
            pending = try pending.filter { entry in
                guard entry.copy.isTerminated else { return true }
                if let restoreFile, let path = entry.path, recordedPaths.insert(path).inserted {
                    try restoreFile.write(contentsOf: Data("\(path)\0".utf8))
                }
                return false
            }
            if pending.isEmpty { break }
            guard ContinuousClock.now < deadline else {
                fail("Alternative Tab did not quit.")
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        }
    case "ready":
        waitForShortcut(in: app)
        if copies().count > 1 {
            fail("Quit the other running copy of Alternative Tab, then rerun scripts/demo.sh.")
        }
        guard let pointer = CGEvent(source: nil)?.location, CGDisplayBounds(CGMainDisplayID()).contains(pointer) else {
            fail("Move the pointer to the main display, then rerun scripts/demo.sh.")
        }
    case "panel-visible":
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                 kCGNullWindowID) as? [[String: Any]] ?? []
        guard let pid = app()?.processIdentifier,
              windows.contains(where: {
                  guard $0[kCGWindowOwnerPID as String] as? pid_t == pid,
                        let layer = $0[kCGWindowLayer as String] as? Int else { return false }
                  // AppKit can place a floating NSPanel on the floating window layer.
                  return layer == NSWindow.Level.floating.rawValue || layer == NSWindow.Level.popUpMenu.rawValue
              }) else {
            fail("Alternative Tab did not show its panel. Check the menu bar status and try again.")
        }
    default:
        fail("Unknown app operation.")
    }
case "quick", "cycle", "cancel":
    guard let front = NSWorkspace.shared.frontmostApplication,
          front.bundleIdentifier == "com.apple.TextEdit",
          let window: AXUIElement = attribute(AXUIElementCreateApplication(front.processIdentifier),
                                              kAXFocusedWindowAttribute),
          let title: String = attribute(window, kAXTitleAttribute),
          title == CommandLine.arguments[2] else {
        fail("The demo document lost focus before the shortcut.")
    }
    post(command, down: true, flags: commandFlags)
    waitBriefly()
    tap(tab)
    waitBriefly()
    switch operation {
    case "cycle":
        Thread.sleep(forTimeInterval: 0.6)
        tap(tab)
        Thread.sleep(forTimeInterval: 0.6)
        post(shift, down: true, flags: [commandFlags, shiftFlags])
        waitBriefly()
        tap(tab, flags: [commandFlags, shiftFlags])
        waitBriefly()
        post(shift, down: false, flags: commandFlags)
        // Keep Cmd down until the screenshot completes.
    case "cancel":
        Thread.sleep(forTimeInterval: 0.5)
        tap(escape)
        waitBriefly()
        post(command, down: false, flags: [])
    default:
        post(command, down: false, flags: [])
    }
case "commit":
    post(command, down: false, flags: [])
case "release":
    post(shift, down: false, flags: [])
    post(command, down: false, flags: [])
default:
    fail("Unknown demo operation.")
}
