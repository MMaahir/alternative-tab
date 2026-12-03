import CoreGraphics
import Foundation
import OSLog
import SwitcherCore
import SwitcherMac
import SwitcherUI

/// Shows, updates, and hides the window tiles. The real panel is `SwitcherPanel`.
@MainActor
protocol InteractionPanel: AnyObject {
    var onHover: ((Int) -> Void)? { get set }
    var onClick: ((Int) -> Void)? { get set }
    func show(items: [WindowInfo], selectedIndex: Int, previews: [WindowID: CGImage]?)
    func updateSelection(index: Int)
    func updatePreview(_ image: CGImage, for id: WindowID)
    func hide()
}

extension SwitcherPanel: InteractionPanel {}

/// Controls the keyboard tap during an interaction. The real adapter is `MacKeyboardEventSource`.
@MainActor
protocol InteractionKeyboard: AnyObject {
    /// Lets the tap consume the first shortcut press. Reads no app state from the tap thread.
    func setCanOpen(_ allowed: Bool)
    /// Ends the tap's current interaction so a later modifier release has no effect.
    func resetInteraction()
}

extension MacKeyboardEventSource: InteractionKeyboard {}

/// A scheduled show delay that can be retired.
@MainActor
protocol ScheduledShow {
    func cancel()
}

extension Task: ScheduledShow {}

/// Runs the show delay. The real scheduler sleeps in a task on the main actor.
@MainActor
protocol ShowDelayScheduling {
    /// Runs the action on the main actor after the delay. The action never runs after cancel.
    func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) -> any ScheduledShow
}

struct TaskShowDelay: ShowDelayScheduling {
    func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) -> any ScheduledShow {
        Task { @MainActor in
            do {
                try await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                action()
            } catch {
                // The interaction ended before the delay elapsed.
            }
        }
    }
}

/// Runs one Cmd+Tab interaction at a time, from the first press to activation.
/// It owns the session, the show delay, the recent window list, activation with rollback,
/// and preview capture for the visible panel.
/// Opening reads only the in-memory recent list.
@MainActor
final class SwitcherInteraction {
    static let showDelay: Duration = .milliseconds(150)

    private let panel: any InteractionPanel
    private let keyboard: any InteractionKeyboard
    private let activator: any WindowActivator
    private let previews: WindowPreviews
    private let scheduler: any ShowDelayScheduling
    private let logger = Logger(subsystem: "AlternativeTab", category: "Application")

    private var recent = RecentWindows()
    private var session = SwitcherSession()
    private var showDelay: (any ScheduledShow)?
    private(set) var activation: Task<Void, Never>?

    init(
        panel: any InteractionPanel,
        keyboard: any InteractionKeyboard,
        activator: any WindowActivator,
        previews: WindowPreviews,
        scheduler: any ShowDelayScheduling = TaskShowDelay()
    ) {
        self.panel = panel
        self.keyboard = keyboard
        self.activator = activator
        self.previews = previews
        self.scheduler = scheduler
        keyboard.setCanOpen(false)
        panel.onHover = { [weak self] index in self?.handleSession(.select(index: index)) }
        panel.onClick = { [weak self] index in self?.handleSession(.click(index: index)) }
    }

    /// The windows in most recently used order.
    var recentWindows: [WindowInfo] { recent.orderedWindows }

    /// Changes on each Space change. A catalog snapshot read for an older value is stale.
    var space: UUID { recent.space }

    func recordFocus(_ id: WindowID) {
        recent.recordFocus(id)
    }

    /// Applies a catalog snapshot and lets the tap open when the list has windows.
    /// Returns false and changes nothing if the snapshot is from an older Space.
    func applySnapshot(_ windows: [WindowInfo], for space: UUID) -> Bool {
        guard recent.applySnapshot(windows, for: space) else { return false }
        keyboard.setCanOpen(recent.canOpen)
        previews.retain(recent.orderedWindows)
        return true
    }

    func handle(_ event: ShortcutEvent) {
        switch event {
        case .open(let backwards):
            let windows = recent.orderedWindows
            guard !windows.isEmpty else {
                // The list may have changed since the tap allowed this event.
                keyboard.resetInteraction()
                return
            }
            handleSession(.open(items: windows, backwards: backwards))
        case .next:
            handleSession(.next)
        case .previous:
            handleSession(.previous)
        case .commit:
            handleSession(.commit)
        case .cancel:
            handleSession(.cancel)
        }
    }

    /// Ends the interaction, hides the panel, and starts a new Space generation.
    /// The recent list stays available for the next press.
    func spaceDidChange() {
        keyboard.resetInteraction()
        reset()
        recent.changeSpace()
    }

    /// Ends any interaction, retires the show delay, stops capture, and hides the panel.
    func reset() {
        session = SwitcherSession()
        showDelay?.cancel()
        showDelay = nil
        previews.stop()
        panel.hide()
    }

    /// Cancels a running activation, forgets the recent list, and drops cached previews.
    func stop() {
        activation?.cancel()
        activation = nil
        recent = RecentWindows()
        previews.clear()
    }

    private func handleSession(_ input: SwitcherSession.Input) {
        let previousState = session.state
        let effects = session.handle(input)
        if previousState == .idle, session.state == .pending {
            showDelay = scheduler.schedule(after: Self.showDelay) { [weak self] in
                self?.handleSession(.showDelayElapsed)
            }
        } else if session.state == .idle {
            showDelay?.cancel()
            showDelay = nil
            if previousState == .showing, case .click = input {
                keyboard.resetInteraction()
            }
        }

        for effect in effects {
            switch effect {
            case .showPanel(let items, let index):
                panel.show(items: items, selectedIndex: index, previews: previews.cachedFrames(for: items))
                // Capture starts after the panel is on screen and never delays it.
                previews.start(for: items) { [weak panel] id, frame in
                    panel?.updatePreview(frame, for: id)
                }
            case .updateSelection(let index):
                panel.updateSelection(index: index)
            case .hidePanel:
                previews.stop()
                panel.hide()
            case .activate(let window):
                let id = recent.beginActivation(of: window.id)
                activation?.cancel()
                activation = Task { [weak self, activator, logger] in
                    do {
                        try await activator.activate(window)
                        self?.recent.finishActivation(id)
                    } catch {
                        self?.recent.finishActivation(id, error: error)
                        guard !(error is CancellationError) else { return }
                        logger.error("Window activation failed. \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        }
    }
}
