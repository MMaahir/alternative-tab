import Dispatch
import Foundation
import OSLog
import SwitcherCore
import Synchronization

@MainActor
public final class MacKeyboardEventSource: KeyboardEventSource {
    public enum StartError: LocalizedError {
        case tapCreationFailed
        case runLoopSourceCreationFailed
        case tapEnableFailed

        public var errorDescription: String? {
            switch self {
            case .tapCreationFailed:
                "Could not create the keyboard event tap. Check Accessibility permission for Alternative Tab."
            case .runLoopSourceCreationFailed:
                "Could not create the run loop source for the keyboard event tap."
            case .tapEnableFailed:
                "macOS did not enable the keyboard event tap."
            }
        }
    }

    private struct Capture: Sendable {
        let id: UUID
        let thread: KeyboardTapThread
    }

    private final class OpenGate: Sendable {
        let allowed = Atomic(true)
    }

    private let logger = Logger(subsystem: "AlternativeTab", category: "Keyboard")
    private let openGate = OpenGate()
    private var capture: Capture?

    public init() {}

    deinit {
        capture?.thread.stop()
    }

    /// Starts capture. Call stop before starting with a different shortcut or callback.
    public func start(
        shortcut: ShortcutConfig,
        onEvent: @escaping @MainActor (ShortcutEvent) -> Void
    ) throws(StartError) {
        try start(shortcut: shortcut, onFailure: {}, onEvent: onEvent)
    }

    public func start(
        shortcut: ShortcutConfig,
        onFailure: @escaping @MainActor () -> Void,
        onEvent: @escaping @MainActor (ShortcutEvent) -> Void
    ) throws(StartError) {
        guard capture == nil else { return }

        let id = UUID()
        let thread = try KeyboardTapThread(
            shortcut: shortcut,
            canOpen: { [openGate] in openGate.allowed.load(ordering: .acquiring) },
            deliver: { [weak self] event, generation in
                DispatchQueue.main.async {
                    guard let capture = self?.capture, capture.id == id,
                          capture.thread.isCurrentInteraction(generation) else { return }
                    onEvent(event)
                }
            },
            didExit: { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.capture?.id == id else { return }
                    self.capture = nil
                    self.logger.error("The keyboard event tap stopped. Shortcut capture must be restarted.")
                    onFailure()
                }
            }
        )
        capture = Capture(id: id, thread: thread)
    }

    public func setCanOpen(_ allowed: Bool) {
        openGate.allowed.store(allowed, ordering: .releasing)
    }

    public func resetInteraction() {
        capture?.thread.resetInteraction()
    }

    public func stop() {
        let current = capture
        // Invalidate queued deliveries before waiting for the tap thread.
        capture = nil
        current?.thread.stop()
    }
}
