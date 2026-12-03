import CoreFoundation
import CoreGraphics
import Dispatch
import Foundation
import SwitcherCore
import Synchronization

final class KeyboardTapThread: Sendable {
    typealias StartError = MacKeyboardEventSource.StartError

    // Other threads only schedule blocks and wake this run loop.
    private struct RunningTap: @unchecked Sendable {
        let runLoop: CFRunLoop
        let reset: @Sendable () -> Void
    }

    private let startup = Mutex<Result<RunningTap, StartError>?>(nil)
    private let finished = DispatchGroup()
    private let interactionGeneration = Atomic<UInt64>(0)

    init(
        shortcut: ShortcutConfig,
        canOpen: @escaping @Sendable () -> Bool,
        deliver: @escaping @Sendable (ShortcutEvent, UInt64) -> Void,
        didExit: @escaping @Sendable () -> Void
    ) throws(StartError) {
        let ready = DispatchSemaphore(value: 0)
        finished.enter()
        let thread = Thread {
            defer { self.finished.leave() }
            let tap = KeyboardTap(
                shortcut: shortcut, canOpen: canOpen, generation: {
                    self.interactionGeneration.load(ordering: .acquiring)
                }, deliver: deliver
            )
            do throws(StartError) {
                try tap.run {
                    let running = RunningTap(runLoop: CFRunLoopGetCurrent()) { [weak tap] in
                        tap?.synchronizeInteraction()
                    }
                    self.startup.withLock { $0 = .success(running) }
                    ready.signal()
                }
                didExit()
            } catch {
                self.startup.withLock { $0 = .failure(error) }
                ready.signal()
            }
        }
        thread.name = "AlternativeTab.KeyboardTap"
        thread.start()

        ready.wait()
        let failure = startup.withLock { result -> StartError? in
            guard case .failure(let error) = result else { return nil }
            return error
        }
        if let failure {
            finished.wait()
            throw failure
        }
    }

    func isCurrentInteraction(_ generation: UInt64) -> Bool {
        interactionGeneration.load(ordering: .relaxed) == generation
    }

    func resetInteraction() {
        // Reject events already queued for the main actor and reset before handling more input.
        interactionGeneration.wrappingAdd(1, ordering: .releasing)
        startup.withLock { result in
            guard case .success(let running) = result else { return }
            CFRunLoopPerformBlock(running.runLoop, CFRunLoopMode.defaultMode.rawValue, running.reset)
            CFRunLoopWakeUp(running.runLoop)
        }
    }

    func stop() {
        startup.withLock { result in
            guard case .success(let running) = result else { return }
            // Queue the stop so it also works before the worker enters CFRunLoopRun.
            CFRunLoopPerformBlock(running.runLoop, CFRunLoopMode.defaultMode.rawValue) {
                CFRunLoopStop(CFRunLoopGetCurrent())
            }
            CFRunLoopWakeUp(running.runLoop)
        }
        finished.wait()
    }
}

/// All mutable state is accessed only on the tap thread, including queued resets.
private final class KeyboardTap: @unchecked Sendable {
    private var translator: ShortcutTranslator
    private let canOpen: @Sendable () -> Bool
    private let generation: @Sendable () -> UInt64
    private let deliver: @Sendable (ShortcutEvent, UInt64) -> Void
    private var port: CFMachPort?
    private var currentGeneration: UInt64 = 0
    private var watchdog: Timer?

    init(
        shortcut: ShortcutConfig,
        canOpen: @escaping @Sendable () -> Bool,
        generation: @escaping @Sendable () -> UInt64,
        deliver: @escaping @Sendable (ShortcutEvent, UInt64) -> Void
    ) {
        translator = ShortcutTranslator(shortcut: shortcut)
        self.canOpen = canOpen
        self.generation = generation
        self.deliver = deliver
    }

    func run(onReady: () -> Void) throws(MacKeyboardEventSource.StartError) {
        let mask = (CGEventMask(1) << CGEventType.keyDown.rawValue)
            | (CGEventMask(1) << CGEventType.keyUp.rawValue)
            | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
        let context = Unmanaged.passRetained(self)
        defer { context.release() }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let tap = Unmanaged<KeyboardTap>.fromOpaque(context).takeUnretainedValue()
                return tap.handle(type, event)
            },
            userInfo: context.toOpaque()
        ) else {
            throw .tapCreationFailed
        }
        defer { CFMachPortInvalidate(tap) }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            throw .runLoopSourceCreationFailed
        }
        port = tap
        let runLoop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(runLoop, source, .defaultMode)
        defer { CFRunLoopRemoveSource(runLoop, source, .defaultMode) }

        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap) else { throw .tapEnableFailed }
        onReady()
        defer { watchdog?.invalidate() }
        CFRunLoopRun()
    }

    func synchronizeInteraction() {
        let latest = generation()
        guard currentGeneration != latest else { return }
        currentGeneration = latest
        translator.resetInteraction()
        updateWatchdog()
    }

    private func updateWatchdog() {
        guard translator.isActive else {
            watchdog?.invalidate()
            watchdog = nil
            return
        }
        guard watchdog == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.synchronizeInteraction()
            guard self.translator.isActive else { return }
            let flags = CGEventSource.flagsState(.combinedSessionState)
            if let cancellation = self.translator.cancelIfModifierIsUp(flags) {
                self.deliver(cancellation, self.currentGeneration)
                self.updateWatchdog()
            }
        }
        watchdog = timer
        RunLoop.current.add(timer, forMode: .default)
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        synchronizeInteraction()
        defer { updateWatchdog() }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let cancellation = translator.handle(type).event { deliver(cancellation, currentGeneration) }
            if let port {
                CGEvent.tapEnable(tap: port, enable: true)
                if !CGEvent.tapIsEnabled(tap: port) { CFRunLoopStop(CFRunLoopGetCurrent()) }
            }
            return Unmanaged.passUnretained(event)
        }

        let decision = translator.handle(
            type,
            keyCode: event.getIntegerValueField(.keyboardEventKeycode),
            flags: event.flags,
            isAutorepeat: type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            canOpen: canOpen()
        )
        if let shortcutEvent = decision.event { deliver(shortcutEvent, currentGeneration) }
        return decision.consume ? nil : Unmanaged.passUnretained(event)
    }
}
