import Foundation
import SwitcherCore
import Testing
@testable import AlternativeTab

private func window(_ name: String) -> WindowInfo {
    WindowInfo(id: WindowID(rawValue: name), pid: 1, appName: "Test", title: name)
}

private struct ActivationFailure: Error {}

@Test func spaceChangeKeepsRecencyAndLetsThePanelReopenImmediately() {
    var recent = RecentWindows()
    let oldSpace = recent.space
    let first = window("first")
    let second = window("second")
    let otherDesktop = WindowInfo(
        id: second.id, pid: second.pid, appName: second.appName, title: second.title,
        otherSpace: .desktop(1), isMinimized: true
    )

    #expect(!recent.canOpen)
    let appliedInitialSnapshot = recent.applySnapshot([first, second], for: oldSpace)
    #expect(appliedInitialSnapshot)
    recent.recordFocus(second.id)
    recent.changeSpace()
    #expect(recent.canOpen)
    #expect(recent.orderedWindows == [second, first])
    let appliedStaleSnapshot = recent.applySnapshot([first], for: oldSpace)
    #expect(!appliedStaleSnapshot)
    let appliedNewSnapshot = recent.applySnapshot([first, otherDesktop], for: recent.space)
    #expect(appliedNewSnapshot)
    #expect(recent.orderedWindows == [otherDesktop, first])
}

@Test func activationFailureRestoresOrderWithLatestWindowMetadata() {
    var recent = RecentWindows()
    let first = window("first")
    let second = window("second")
    let renamed = WindowInfo(id: second.id, pid: second.pid, appName: second.appName, title: "renamed")
    _ = recent.applySnapshot([first, second], for: recent.space)
    let activation = recent.beginActivation(of: second.id)
    #expect(recent.orderedWindows == [second, first])
    _ = recent.applySnapshot([renamed, first], for: recent.space)
    recent.finishActivation(activation, error: ActivationFailure())
    #expect(recent.orderedWindows == [first, renamed])
}

@Test func oldFailureKeepsNewerFocusAndNewerActivation() {
    var recent = RecentWindows()
    let first = window("first")
    let second = window("second")
    let third = window("third")
    _ = recent.applySnapshot([first, second, third], for: recent.space)
    let activationBeforeFocus = recent.beginActivation(of: second.id)
    recent.recordFocus(third.id)
    recent.finishActivation(activationBeforeFocus, error: ActivationFailure())
    #expect(recent.orderedWindows == [third, second, first])
    let activation = recent.beginActivation(of: first.id)
    let newerActivation = recent.beginActivation(of: second.id)
    recent.finishActivation(activation, error: ActivationFailure())
    #expect(recent.orderedWindows == [second, first, third])
    recent.finishActivation(newerActivation, error: CancellationError())
    #expect(recent.orderedWindows == [second, first, third])
}

@Test func refreshKeepsTargetFirstDuringAndAfterSuccessfulActivation() {
    var recent = RecentWindows()
    let first = window("first")
    let second = window("second")
    _ = recent.applySnapshot([first, second], for: recent.space)
    recent.recordFocus(first.id)
    let activation = recent.beginActivation(of: second.id)
    _ = recent.applySnapshot([first, second], for: recent.space)
    #expect(recent.orderedWindows == [second, first])
    recent.finishActivation(activation)
    _ = recent.applySnapshot([first, second], for: recent.space)
    #expect(recent.orderedWindows == [second, first])
}
