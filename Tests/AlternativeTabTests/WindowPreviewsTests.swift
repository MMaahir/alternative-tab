import CoreGraphics
import SwitcherCore
import Testing
@testable import AlternativeTab

private func window(_ name: String, otherSpace: WindowInfo.OtherSpace? = nil, minimized: Bool = false) -> WindowInfo {
    WindowInfo(
        id: WindowID(rawValue: name), pid: 1, appName: "Test", title: name,
        otherSpace: otherSpace, isMinimized: minimized
    )
}

private func frame() -> CGImage {
    let context = CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
    )!
    return context.makeImage()!
}

@MainActor
private final class FakeCapture: WindowFrameCapturing {
    var started: [[WindowID]] = []
    var stopCount = 0
    var deliver: [@MainActor (WindowID, CGImage) -> Void] = []
    var reportAccess: [@MainActor (Bool) -> Void] = []

    func start(
        windows: [WindowID],
        onAccess: @escaping @MainActor (Bool) -> Void,
        onFrame: @escaping @MainActor (WindowID, CGImage) -> Void
    ) {
        started.append(windows)
        deliver.append(onFrame)
        reportAccess.append(onAccess)
    }

    func stop() {
        stopCount += 1
    }
}

@Test func cacheKeepsTheNewestFramesAndDropsClosedWindows() {
    var cache = PreviewCache(capacity: 2)
    let a = WindowID(rawValue: "a")
    let b = WindowID(rawValue: "b")
    let c = WindowID(rawValue: "c")
    cache.store(frame(), for: a)
    cache.store(frame(), for: b)
    cache.store(frame(), for: a)
    cache.store(frame(), for: c)

    #expect(cache.count == 2)
    #expect(cache.frame(for: a) != nil)
    #expect(cache.frame(for: b) == nil)

    cache.retain([c])
    #expect(cache.count == 1)
    #expect(cache.frame(for: a) == nil)
}

@MainActor
@Test func framesFromAnEndedPanelSessionAreIgnored() {
    let capture = FakeCapture()
    let previews = WindowPreviews(capture: capture, isAllowed: true)
    let windows = [window("front"), window("away", otherSpace: .desktop(2)), window("small", minimized: true)]
    var shown: [WindowID] = []

    previews.start(for: windows) { id, _ in shown.append(id) }
    #expect(capture.started == [[WindowID(rawValue: "front")]])
    let firstSession = capture.deliver[0]
    firstSession(WindowID(rawValue: "front"), frame())
    #expect(shown.count == 1)

    previews.stop()
    #expect(capture.stopCount == 1)
    firstSession(WindowID(rawValue: "front"), frame())
    #expect(shown.count == 1)

    previews.start(for: windows) { id, _ in shown.append(id) }
    firstSession(WindowID(rawValue: "front"), frame())
    #expect(shown.count == 1)
    capture.deliver[1](WindowID(rawValue: "front"), frame())
    #expect(shown.count == 2)
    #expect(previews.cachedFrames(for: windows)?.keys.sorted { $0.rawValue < $1.rawValue }
        == [WindowID(rawValue: "front")])
}

@MainActor
private final class IdlePanel: InteractionPanel {
    var onHover: ((Int) -> Void)?
    var onClick: ((Int) -> Void)?
    func show(items: [WindowInfo], selectedIndex: Int, previews: [WindowID: CGImage]?) {}
    func updateSelection(index: Int) {}
    func updatePreview(_ image: CGImage, for id: WindowID) {}
    func hide() {}
}

@MainActor
private final class IdleKeyboard: InteractionKeyboard {
    func setCanOpen(_ allowed: Bool) {}
    func resetInteraction() {}
}

@MainActor
private final class IdleActivator: WindowActivator {
    func activate(_ window: WindowInfo) async throws {}
}

@MainActor
@Test func cacheDropsClosedWindowsOnRefreshAndEverythingWhenAccessIsLost() {
    let capture = FakeCapture()
    let previews = WindowPreviews(capture: capture, isAllowed: true)
    let interaction = SwitcherInteraction(
        panel: IdlePanel(), keyboard: IdleKeyboard(), activator: IdleActivator(), previews: previews
    )
    let open = window("open")
    let closed = window("closed")
    _ = interaction.applySnapshot([open, closed], for: interaction.space)
    previews.start(for: [open, closed]) { _, _ in }
    capture.deliver[0](open.id, frame())
    capture.deliver[0](closed.id, frame())
    previews.stop()
    #expect(previews.cachedFrameCount == 2)

    // A background refresh without the closed window drops its frame. The panel never opens.
    _ = interaction.applySnapshot([open], for: interaction.space)
    #expect(previews.cachedFrameCount == 1)

    // The capture adapter reports lost access.
    previews.start(for: [open]) { _, _ in }
    capture.reportAccess[1](false)
    #expect(previews.cachedFrameCount == 0)
    #expect(capture.stopCount == 2)
    #expect(previews.cachedFrames(for: [open]) == nil)

    // The permission timer reports lost access after access came back.
    previews.updateAccess(true)
    previews.start(for: [open]) { _, _ in }
    capture.deliver[2](open.id, frame())
    #expect(previews.cachedFrameCount == 1)
    previews.updateAccess(false)
    #expect(previews.cachedFrameCount == 0)

    // Losing Accessibility stops the integrations, which drops the cache.
    previews.updateAccess(true)
    previews.start(for: [open]) { _, _ in }
    capture.deliver[3](open.id, frame())
    interaction.stop()
    #expect(previews.cachedFrameCount == 0)
}
