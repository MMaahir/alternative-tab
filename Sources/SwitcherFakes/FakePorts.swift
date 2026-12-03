import SwitcherCore

@MainActor
public final class FakeKeyboardEventSource: KeyboardEventSource {
    public private(set) var shortcut: ShortcutConfig?
    private var onEvent: (@MainActor (ShortcutEvent) -> Void)?

    public init() {}

    public func start(
        shortcut: ShortcutConfig,
        onEvent: @escaping @MainActor (ShortcutEvent) -> Void
    ) throws {
        self.shortcut = shortcut
        self.onEvent = onEvent
    }

    public func stop() {
        shortcut = nil
        onEvent = nil
    }

    public func emit(_ event: ShortcutEvent) {
        onEvent?(event)
    }
}

@MainActor
public final class FakeWindowCatalog: WindowCatalog {
    public var windows: [WindowInfo]

    public init(windows: [WindowInfo] = []) {
        self.windows = windows
    }

    public func currentSpaceWindows() async throws -> [WindowInfo] {
        windows
    }
}

@MainActor
public final class FakeFocusObserver: FocusObserver {
    private var onFocus: (@MainActor (WindowID) -> Void)?

    public init() {}

    public func start(onFocus: @escaping @MainActor (WindowID) -> Void) throws {
        self.onFocus = onFocus
    }

    public func stop() {
        onFocus = nil
    }

    public func emitFocus(of id: WindowID) {
        onFocus?(id)
    }
}

@MainActor
public final class FakeWindowActivator: WindowActivator {
    public private(set) var activations: [WindowInfo] = []

    public init() {}

    public func activate(_ window: WindowInfo) async throws {
        activations.append(window)
    }
}

@MainActor
public final class FakePermissionChecker: PermissionChecker {
    public var isTrusted: Bool
    public private(set) var settingsOpenCount = 0

    public init(isTrusted: Bool = true) {
        self.isTrusted = isTrusted
    }

    public func isAccessibilityTrusted() -> Bool {
        isTrusted
    }

    public func openAccessibilitySettings() {
        settingsOpenCount += 1
    }
}
