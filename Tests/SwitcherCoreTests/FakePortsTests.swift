import SwitcherCore
import SwitcherFakes
import Testing

@MainActor
@Test func fakeKeyboardDeliversEventsOnlyDuringCapture() throws {
    let keyboard = FakeKeyboardEventSource()
    let shortcut = ShortcutConfig(modifier: .option)
    var received: [ShortcutEvent] = []

    keyboard.emit(.next)
    try keyboard.start(shortcut: shortcut) { received.append($0) }
    #expect(keyboard.shortcut == shortcut)
    keyboard.emit(.open())
    keyboard.emit(.commit)
    keyboard.stop()
    keyboard.stop()
    keyboard.emit(.cancel)

    #expect(received == [.open(), .commit])
    #expect(keyboard.shortcut == nil)
}

@MainActor
@Test func fakeFocusObserverDeliversChangesOnlyDuringObservation() throws {
    let observer = FakeFocusObserver()
    let first = WindowID(rawValue: "first")
    let second = WindowID(rawValue: "second")
    var received: [WindowID] = []

    observer.emitFocus(of: first)
    try observer.start { received.append($0) }
    observer.emitFocus(of: first)
    observer.emitFocus(of: second)
    observer.stop()
    observer.stop()
    observer.emitFocus(of: first)

    #expect(received == [first, second])
}

@MainActor
@Test func fakeCatalogReturnsSuppliedSnapshot() async throws {
    let first = SampleWindow.make(id: "first")
    let second = SampleWindow.make(id: "second")
    let catalog = FakeWindowCatalog(windows: [second, first])

    #expect(try await catalog.currentSpaceWindows() == [second, first])
    catalog.windows = [first]
    #expect(try await catalog.currentSpaceWindows() == [first])
}

@MainActor
@Test func fakeActivatorRecordsActivationsInOrder() async throws {
    let first = SampleWindow.make(id: "first")
    let second = SampleWindow.make(id: "second")
    let activator = FakeWindowActivator()

    try await activator.activate(second)
    try await activator.activate(first)

    #expect(activator.activations == [second, first])
}

@MainActor
@Test func fakePermissionCheckerReportsTrustAndRecordsSettingsOpens() {
    let checker = FakePermissionChecker(isTrusted: false)
    #expect(!checker.isAccessibilityTrusted())

    checker.openAccessibilitySettings()
    checker.openAccessibilitySettings()
    checker.isTrusted = true

    #expect(checker.isAccessibilityTrusted())
    #expect(checker.settingsOpenCount == 2)
}

@Test func sampleWindowSuppliesIdentityAndMetadata() {
    let sample = SampleWindow.make(
        id: "editor-document",
        title: "Draft",
        appName: "Editor",
        pid: 100,
        bundleIdentifier: "example.editor"
    )

    #expect(sample == WindowInfo(
        id: WindowID(rawValue: "editor-document"),
        pid: 100,
        appName: "Editor",
        title: "Draft",
        bundleIdentifier: "example.editor"
    ))
}
