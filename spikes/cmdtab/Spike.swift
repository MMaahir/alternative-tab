import ApplicationServices
import Darwin
import Dispatch
import Foundation

private let tab: Int64 = 48
private let escape: Int64 = 53

private struct SpikeError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private final class Log {
    private let queue = DispatchQueue(label: "cmdtab.log")
    private let format = ISO8601DateFormatter()
    private let file: FileHandle

    init(_ url: URL) throws {
        let fd = open(url.path, O_CREAT | O_WRONLY | O_APPEND | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw SpikeError("Could not open \(url.path)") }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    func write(_ message: String) {
        let time = Date()
        queue.async {
            let line = Data("\(self.format.string(from: time)) \(message)\n".utf8)
            try? self.file.write(contentsOf: line)
            try? FileHandle.standardOutput.write(contentsOf: line)
        }
    }

    func flush() { queue.sync {} }
}

private struct Decision: Equatable {
    var consume = false
    var action: String?
}

private struct Shortcut {
    let modifier: CGEventFlags
    var active = false
    private var heldKeys: Set<Int64> = []
    private let modifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]

    init(modifier: CGEventFlags) { self.modifier = modifier }

    mutating func reset() -> Bool {
        let wasActive = active
        active = false
        heldKeys.removeAll()
        return wasActive
    }

    mutating func handle(_ type: CGEventType, _ event: CGEvent) -> Decision {
        if type == .flagsChanged {
            if active && !event.flags.contains(modifier) {
                active = false
                return Decision(action: "commit")
            }
            return Decision()
        }

        let key = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyUp {
            return Decision(consume: heldKeys.remove(key) != nil)
        }
        guard type == .keyDown else { return Decision() }

        if heldKeys.contains(key) { return Decision(consume: true) }
        guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return Decision() }

        if key == escape && active && event.flags.contains(modifier) {
            active = false
            heldKeys.insert(key)
            return Decision(consume: true, action: "cancel")
        }
        let flags = event.flags.intersection(modifiers)
        guard key == tab, flags == modifier || flags == [modifier, .maskShift] else {
            return Decision()
        }

        heldKeys.insert(key)
        let backward = flags.contains(.maskShift)
        if active { return Decision(consume: true, action: backward ? "previous" : "next") }
        active = true
        return Decision(consume: true, action: backward ? "open direction=previous" : "open")
    }
}

private final class KeyboardTap {
    private var shortcut: Shortcut
    private let log: Log
    private var port: CFMachPort?
    private var source: CFRunLoopSource?

    init(modifier: CGEventFlags, log: Log) {
        shortcut = Shortcut(modifier: modifier)
        self.log = log
    }

    func start(at location: CGEventTapLocation) throws {
        let eventTypes: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        let mask = eventTypes.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: location,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let keyboard = Unmanaged<KeyboardTap>.fromOpaque(info).takeUnretainedValue()
                return keyboard.handle(type, event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            throw SpikeError("Active tap creation failed. Check Accessibility and relaunch. The SDK documents HID taps as root-only.")
        }
        port = tap
        source = runLoopSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap) else { throw SpikeError("Active tap could not be enabled.") }
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMachPortInvalidate(port) }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if shortcut.reset() { log.write("cancel (tap interrupted)") }
            guard let port else { return Unmanaged.passUnretained(event) }
            CGEvent.tapEnable(tap: port, enable: true)
            let enabled = CGEvent.tapIsEnabled(tap: port)
            let cause = type == .tapDisabledByTimeout ? "timeout" : "user input"
            log.write("tap disabled by \(cause), re-enabled=\(enabled)")
            if !enabled { CFRunLoopStop(CFRunLoopGetMain()) }
            return Unmanaged.passUnretained(event)
        }

        let decision = shortcut.handle(type, event)
        if let action = decision.action { log.write(action) }
        return decision.consume ? nil : Unmanaged.passUnretained(event)
    }
}

private final class NativeHotKeys {
    private typealias ReadEnabled = @convention(c) (Int32) -> Bool
    private typealias SetEnabled = @convention(c) (Int32, Bool) -> Int32
    private typealias ReadValue = @convention(c) (
        Int32, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>
    ) -> Int32

    private struct Binding: Codable {
        let id: Int32
        let key: Int32
        let modifiers: UInt32
        let enabled: Bool
    }

    private let handle: UnsafeMutableRawPointer
    private let readEnabled: ReadEnabled
    private let setEnabled: SetEnabled
    private let readValue: ReadValue
    private let journal: URL
    private let log: Log

    init(directory: URL, log: Log) throws {
        guard let library = dlopen(
            "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY | RTLD_LOCAL
        ) else { throw SpikeError("Could not open CoreGraphics.") }
        guard let read = dlsym(library, "CGSIsSymbolicHotKeyEnabled"),
              let set = dlsym(library, "CGSSetSymbolicHotKeyEnabled"),
              let value = dlsym(library, "CGSGetSymbolicHotKeyValue") else {
            dlclose(library)
            throw SpikeError("The private hotkey APIs are unavailable.")
        }
        handle = library
        readEnabled = unsafeBitCast(read, to: ReadEnabled.self)
        setEnabled = unsafeBitCast(set, to: SetEnabled.self)
        readValue = unsafeBitCast(value, to: ReadValue.self)
        journal = directory.appendingPathComponent("hotkey-restore.json")
        self.log = log
    }

    deinit { dlclose(handle) }

    private func bindings() throws -> [Binding] {
        try [Int32(1), 2].map { id in
            var character: Int32 = 0
            var key: Int32 = 0
            var modifiers: Int32 = 0
            let status = readValue(id, &character, &key, &modifiers)
            guard status == 0 else { throw SpikeError("Reading hotkey \(id) failed with status \(status).") }
            return Binding(id: id, key: key, modifiers: UInt32(bitPattern: modifiers), enabled: readEnabled(id))
        }
    }

    func inspect() throws {
        for binding in try bindings() {
            let flags = String(binding.modifiers, radix: 16)
            log.write("hotkey \(binding.id) key=\(binding.key) modifiers=0x\(flags) enabled=\(binding.enabled)")
        }
    }

    private func set(_ binding: Binding, enabled: Bool) throws {
        if readEnabled(binding.id) != enabled {
            let status = setEnabled(binding.id, enabled)
            guard status == 0, readEnabled(binding.id) == enabled else {
                throw SpikeError("Could not set hotkey \(binding.id) enabled=\(enabled), status=\(status).")
            }
        }
        log.write("hotkey \(binding.id) enabled=\(enabled)")
    }

    func disable() throws {
        guard !FileManager.default.fileExists(atPath: journal.path) else {
            throw SpikeError("A restoration file already exists. Run ./run.sh --restore first.")
        }
        let original = try bindings()
        let expected = [CGEventFlags.maskCommand, [.maskCommand, .maskShift]]
        guard zip(original, expected).allSatisfy({ binding, flags in
            binding.key == tab && binding.modifiers == UInt32(flags.rawValue)
        }) else {
            throw SpikeError("Hotkeys 1 and 2 do not match the expected Cmd+Tab bindings. Run ./run.sh --inspect.")
        }

        try JSONEncoder().encode(original).write(to: journal, options: .atomic)
        do {
            for binding in original { try set(binding, enabled: false) }
        } catch {
            log.write("Could not disable both hotkeys. Restoring the original settings.")
            try restore()
            throw error
        }
    }

    func restore() throws {
        guard FileManager.default.fileExists(atPath: journal.path) else {
            log.write("No saved hotkey state to restore.")
            return
        }
        let original = try JSONDecoder().decode([Binding].self, from: Data(contentsOf: journal))
        let current = try bindings()
        guard original.count == current.count,
              zip(original, current).allSatisfy({ saved, live in
                  saved.id == live.id && saved.key == live.key && saved.modifiers == live.modifiers
              }) else {
            throw SpikeError("Saved hotkeys no longer match the current bindings. Sign out and back in to reset the session.")
        }

        var failures: [String] = []
        for binding in original {
            do { try set(binding, enabled: binding.enabled) }
            catch { failures.append(error.localizedDescription) }
        }
        guard failures.isEmpty else { throw SpikeError(failures.joined(separator: " ")) }
        try FileManager.default.removeItem(at: journal)
        log.write("Restored original native hotkey settings.")
    }
}

private func selfTest(log: Log) throws {
    for modifier: CGEventFlags in [.maskCommand, .maskAlternate] {
        var shortcut = Shortcut(modifier: modifier)
        let other: CGEventFlags = modifier == .maskCommand ? .maskAlternate : .maskCommand

        func check(
            _ type: CGEventType, _ key: Int64, _ flags: CGEventFlags,
            _ consume: Bool = false, _ action: String? = nil, repeating: Bool = false
        ) throws {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: type != .keyUp) else {
                throw SpikeError("Could not construct a synthetic keyboard event.")
            }
            event.type = type
            event.flags = flags
            event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
            let actual = shortcut.handle(event.type, event)
            guard actual == Decision(consume: consume, action: action) else {
                throw SpikeError("Synthetic event mismatch for type \(type.rawValue) key \(key). Expected \(action ?? "no action"), got \(actual).")
            }
        }

        try check(.keyDown, tab, other)
        try check(.keyUp, tab, other)
        try check(.flagsChanged, 0, modifier)
        try check(.keyDown, tab, modifier, true, "open")
        try check(.keyDown, tab, modifier, true, repeating: true)
        try check(.keyUp, tab, modifier, true)
        try check(.keyDown, tab, modifier, true, "next")
        try check(.keyUp, tab, modifier, true)
        try check(.flagsChanged, 0, [modifier, .maskShift])
        try check(.keyDown, tab, [modifier, .maskShift], true, "previous")
        try check(.flagsChanged, 0, [], false, "commit")
        try check(.keyUp, tab, [], true)

        try check(.keyDown, tab, [modifier, .maskShift], true, "open direction=previous")
        try check(.keyUp, tab, modifier, true)
        try check(.keyDown, escape, modifier, true, "cancel")
        try check(.flagsChanged, 0, [])
        try check(.keyUp, escape, [], true)
        try check(.keyDown, tab, [modifier, other])
        try check(.keyDown, tab, modifier, true, "open")
        guard shortcut.reset() else { throw SpikeError("Reset should report an interrupted session.") }
        try check(.flagsChanged, 0, [])
    }
    log.write("Self-test passed for Cmd and Option. Synthetic events were evaluated in-process.")
}

private func run(log: Log, directory: URL) throws {
    let args = Array(CommandLine.arguments.dropFirst())
    let flags = Set(args)
    let valid: Set<String> = [
        "--cmd", "--option", "--private", "--hid", "--inspect", "--restore",
        "--self-test", "--request-access", "--timed"
    ]
    guard flags.isSubset(of: valid), flags.count == args.count,
          !(flags.contains("--cmd") && flags.contains("--option")),
          !(flags.contains("--private") && flags.contains("--option")) else {
        throw SpikeError("Usage: ./run.sh [--cmd|--option] [--hid] [--private (Cmd only)] [--timed], or ./run.sh --inspect|--restore|--self-test|--request-access")
    }
    let diagnostics = flags.intersection(["--inspect", "--restore", "--self-test", "--request-access"])
    if let diagnostic = diagnostics.first {
        guard flags.count == 1 else { throw SpikeError("Run \(diagnostic) on its own.") }
        switch diagnostic {
        case "--self-test":
            try selfTest(log: log)
            return
        case "--request-access":
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            let trusted = AXIsProcessTrustedWithOptions(options)
            log.write("Accessibility trusted=\(trusted). Relaunch after granting access.")
            return
        default: break
        }
    }

    // One instance can own or restore the saved state at a time.
    let lock = open(
        directory.appendingPathComponent(".spike.lock").path,
        O_CREAT | O_RDWR | O_NOFOLLOW, 0o600
    )
    guard lock >= 0 else { throw SpikeError("Could not open the spike lock.") }
    defer { close(lock) }
    guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
        throw SpikeError("Another spike instance is running. Stop it first.")
    }

    if flags.contains("--inspect") || flags.contains("--restore") {
        let native = try NativeHotKeys(directory: directory, log: log)
        if flags.contains("--inspect") { try native.inspect() }
        else { try native.restore() }
        return
    }

    let trusted = AXIsProcessTrusted()
    log.write("pid=\(getpid()) Accessibility trusted=\(trusted) Input Monitoring preflight=\(CGPreflightListenEventAccess())")

    // Block default termination and deliver each signal to the run loop's main queue.
    let signals = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler {
            log.write("Stopping on signal \(number).")
            CFRunLoopStop(CFRunLoopGetMain())
        }
        source.resume()
        return source
    }
    defer { for source in signals { source.cancel() } }

    let option = flags.contains("--option")
    let hid = flags.contains("--hid")
    let keyboard = KeyboardTap(modifier: option ? .maskAlternate : .maskCommand, log: log)
    defer { keyboard.stop() }
    try keyboard.start(at: hid ? .cghidEventTap : .cgSessionEventTap)
    guard trusted else {
        throw SpikeError("Grant Accessibility before testing suppression or disabling native hotkeys.")
    }

    let native: NativeHotKeys?
    if flags.contains("--private") {
        native = try NativeHotKeys(directory: directory, log: log)
        try native?.disable()
    } else {
        native = nil
    }

    let location = hid ? "HID" : "session"
    let chord = option ? "Option+Tab" : "Cmd+Tab"
    let mode = native == nil ? "tap only" : "native hotkeys disabled"
    log.write("Ready for \(chord), \(location) tap, \(mode).")
    if flags.contains("--timed") {
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            log.write("Stopping after 30 seconds.")
            CFRunLoopStop(CFRunLoopGetMain())
        }
    }
    CFRunLoopRun()
    try native?.restore()
}

private func main() throws -> Int32 {
    guard let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.bundleURL : nil else {
        throw SpikeError("Launch the signed bundle with ./run.sh.")
    }
    let directory = bundle.deletingLastPathComponent()
    signal(SIGPIPE, SIG_IGN)
    let log = try Log(directory.appendingPathComponent("cmdtab.log"))
    defer { log.flush() }
    do {
        try run(log: log, directory: directory)
        return 0
    } catch {
        log.write("ERROR \(error.localizedDescription)")
        return 1
    }
}

do { exit(try main()) }
catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
