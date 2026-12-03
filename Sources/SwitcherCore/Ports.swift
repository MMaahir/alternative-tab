/// A keyboard input before the app attaches the in-memory window snapshot.
public enum ShortcutEvent: Equatable, Sendable {
    case open(backwards: Bool = false)
    case next
    case previous
    case commit
    case cancel
}

/// Starts and stops shortcut capture on the main actor.
/// Delivers translated events in order on the main actor, outside the tap callback.
@MainActor
public protocol KeyboardEventSource: AnyObject {
    /// Begins capture using the given shortcut. Throws if capture cannot start.
    func start(
        shortcut: ShortcutConfig,
        onEvent: @escaping @MainActor (ShortcutEvent) -> Void
    ) throws

    /// Stops capture and deliveries. Safe to call when already stopped.
    func stop()
}

/// Reads eligible windows on the current Space.
/// Call on the main actor from the background refresh workflow.
@MainActor
public protocol WindowCatalog: AnyObject {
    /// Returns a fresh snapshot of open, non-minimized windows on the current Space.
    /// The adapter runs cross-process queries off the main actor.
    func currentSpaceWindows() async throws -> [WindowInfo]
}

/// Reports focus changes on the main actor using the catalog's window identifiers.
@MainActor
public protocol FocusObserver: AnyObject {
    /// Starts observing changes. Throws if observation cannot start.
    func start(onFocus: @escaping @MainActor (WindowID) -> Void) throws

    /// Stops observation and deliveries. Safe to call when already stopped.
    func stop()
}

/// Focuses a window using the catalog's identifier.
/// Call on the main actor. The adapter runs cross-process calls off that actor.
@MainActor
public protocol WindowActivator: AnyObject {
    /// Brings the window to the front. Throws if the window cannot be focused.
    func activate(_ window: WindowInfo) async throws
}

/// Reads and opens the system Accessibility settings on the main actor.
@MainActor
public protocol PermissionChecker: AnyObject {
    /// Reports Accessibility trust without prompting.
    func isAccessibilityTrusted() -> Bool

    /// Opens the Accessibility permission settings.
    func openAccessibilitySettings()
}
