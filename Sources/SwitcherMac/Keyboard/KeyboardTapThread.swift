import CoreFoundation
import CoreGraphics
import Dispatch
import Foundation
import SwitcherCore
import Synchronization

final class KeyboardTapThread: Sendable {
    typealias StartError = MacKeyboardEventSource.StartError

    private let startup = Mutex<Result<CFRunLoop, StartError>?>(nil)
    private let finished = DispatchGroup()

    init(
        shortcut: ShortcutConfig,
        deliver: @escaping @Sendable (ShortcutEvent) -> Void,
        didExit: @escaping @Sendable () -> Void
    ) throws(StartError) {
        let ready = DispatchSemaphore(value: 0)
        finished.enter()
        let thread = Thread {
            defer { self.finished.leave() }
            let tap = KeyboardTap(shortcut: shortcut, deliver: deliver)
            do throws(StartError) {
                try tap.run {
                    self.startup.withLock { $0 = .success(CFRunLoopGetCurrent()) }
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

    func stop() {
        startup.withLock { result in
            guard case .success(let runLoop) = result else { return }
            // Queue the stop so it also works before the worker enters CFRunLoopRun.
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) {
                CFRunLoopStop(CFRunLoopGetCurrent())
            }
            CFRunLoopWakeUp(runLoop)
        }
        finished.wait()
    }
}

/// The tap thread owns this object for the lifetime of its run loop.
private final class KeyboardTap {
    private var translator: ShortcutTranslator
    private let deliver: @Sendable (ShortcutEvent) -> Void
    private var port: CFMachPort?

    init(shortcut: ShortcutConfig, deliver: @escaping @Sendable (ShortcutEvent) -> Void) {
        translator = ShortcutTranslator(shortcut: shortcut)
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
        CFRunLoopRun()
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let cancellation = translator.handle(type).event { deliver(cancellation) }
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
            isAutorepeat: type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        )
        if let shortcutEvent = decision.event { deliver(shortcutEvent) }
        return decision.consume ? nil : Unmanaged.passUnretained(event)
    }
}
