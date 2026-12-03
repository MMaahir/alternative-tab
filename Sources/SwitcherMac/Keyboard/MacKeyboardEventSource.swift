import Dispatch
import Foundation
import OSLog
import SwitcherCore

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

    private let logger = Logger(subsystem: "AlternativeTab", category: "Keyboard")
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
        guard capture == nil else { return }

        let id = UUID()
        let thread = try KeyboardTapThread(
            shortcut: shortcut,
            deliver: { [weak self] event in
                DispatchQueue.main.async {
                    guard self?.capture?.id == id else { return }
                    onEvent(event)
                }
            },
            didExit: { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.capture?.id == id else { return }
                    self.capture = nil
                    self.logger.error("The keyboard event tap stopped. Shortcut capture must be restarted.")
                }
            }
        )
        capture = Capture(id: id, thread: thread)
    }

    public func stop() {
        let current = capture
        // Invalidate queued deliveries before waiting for the tap thread.
        capture = nil
        current?.thread.stop()
    }
}
