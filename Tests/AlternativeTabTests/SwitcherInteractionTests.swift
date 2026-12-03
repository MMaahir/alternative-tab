import CoreGraphics
import SwitcherCore
import Testing
@testable import AlternativeTab

private func window(_ name: String) -> WindowInfo {
    WindowInfo(id: WindowID(rawValue: name), pid: 1, appName: "Test", title: name)
}

private struct ActivationFailure: Error {}

@MainActor
private final class FakePanel: InteractionPanel {
    var onHover: ((Int) -> Void)?
    var onClick: ((Int) -> Void)?
    var isVisible = false
    var showCount = 0

    func show(items: [WindowInfo], selectedIndex: Int, previews: [WindowID: CGImage]?) {
        isVisible = true
        showCount += 1
    }

    func updateSelection(index: Int) {}
    func updatePreview(_ image: CGImage, for id: WindowID) {}

    func hide() {
        isVisible = false
    }
}

@MainActor
private final class FakeKeyboard: InteractionKeyboard {
    var canOpen = false
    func setCanOpen(_ allowed: Bool) { canOpen = allowed }
    func resetInteraction() {}
}

@MainActor
private final class FakeActivator: WindowActivator {
    var failure: (any Error)?
    var activated: [WindowInfo] = []

    func activate(_ window: WindowInfo) async throws {
        activated.append(window)
        if let failure { throw failure }
    }
}

@MainActor
private final class FakeCapture: WindowFrameCapturing {
    func start(
        windows: [WindowID],
        onAccess: @escaping @MainActor (Bool) -> Void,
        onFrame: @escaping @MainActor (WindowID, CGImage) -> Void
    ) {}
    func stop() {}
}

/// Holds each show delay until the test fires it. Fires nothing after cancel, like the real scheduler.
@MainActor
private final class FakeScheduler: ShowDelayScheduling {
    final class Delay: ScheduledShow {
        let action: @MainActor () -> Void
        var cancelled = false

        init(action: @escaping @MainActor () -> Void) {
            self.action = action
        }

        func cancel() { cancelled = true }

        func fire() {
            if !cancelled { action() }
        }
    }

    var delays: [Delay] = []

    func schedule(after delay: Duration, _ action: @escaping @MainActor () -> Void) -> any ScheduledShow {
        let scheduled = Delay(action: action)
        delays.append(scheduled)
        return scheduled
    }
}

@MainActor
private struct Harness {
    let panel = FakePanel()
    let keyboard = FakeKeyboard()
    let activator = FakeActivator()
    let scheduler = FakeScheduler()
    let interaction: SwitcherInteraction

    init(windows: [WindowInfo]) {
        interaction = SwitcherInteraction(
            panel: panel,
            keyboard: keyboard,
            activator: activator,
            previews: WindowPreviews(capture: FakeCapture(), isAllowed: true),
            scheduler: scheduler
        )
        _ = interaction.applySnapshot(windows, for: interaction.space)
    }
}

@MainActor
@Test func staleShowDelayCannotOpenThePanelInALaterSession() async {
    let harness = Harness(windows: [window("a"), window("b")])

    harness.interaction.handle(.open())
    harness.interaction.handle(.cancel)
    harness.interaction.handle(.open())
    #expect(harness.scheduler.delays.count == 2)

    harness.scheduler.delays[0].fire()
    #expect(!harness.panel.isVisible)

    harness.scheduler.delays[1].fire()
    #expect(harness.panel.isVisible)
}

@MainActor
@Test func quickCommitActivatesWithoutShowingThePanel() async {
    let a = window("a")
    let b = window("b")
    let harness = Harness(windows: [a, b])

    harness.interaction.handle(.open())
    harness.interaction.handle(.commit)
    await harness.interaction.activation?.value

    #expect(harness.activator.activated == [b])
    #expect(harness.panel.showCount == 0)
    harness.scheduler.delays[0].fire()
    #expect(harness.panel.showCount == 0)
}

@MainActor
@Test func failedActivationRestoresTheRecentOrder() async {
    let a = window("a")
    let b = window("b")
    let harness = Harness(windows: [a, b])
    harness.activator.failure = ActivationFailure()

    harness.interaction.handle(.open())
    harness.interaction.handle(.commit)
    #expect(harness.interaction.recentWindows == [b, a])

    await harness.interaction.activation?.value
    #expect(harness.activator.activated == [b])
    #expect(harness.interaction.recentWindows == [a, b])
}

@MainActor
@Test func spaceChangeHidesTheOpenPanel() async {
    let harness = Harness(windows: [window("a"), window("b")])

    harness.interaction.handle(.open())
    harness.scheduler.delays[0].fire()
    #expect(harness.panel.isVisible)

    harness.interaction.spaceDidChange()
    #expect(!harness.panel.isVisible)

    harness.interaction.handle(.commit)
    await harness.interaction.activation?.value
    #expect(harness.activator.activated.isEmpty)
}
