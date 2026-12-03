/// An opaque identifier shared by the catalog, focus observer, and activator.
/// Its value stays stable for the lifetime of an open window.
public struct WindowID: Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

/// Window metadata that can cross actor boundaries.
/// The UI can look up the app icon using the bundle identifier or process ID.
public struct WindowInfo: Equatable, Sendable {
    public enum OtherSpace: Equatable, Sendable {
        case desktop(Int)
        case fullScreen
    }

    public let id: WindowID
    public let pid: Int32
    public let appName: String
    public let title: String
    public let bundleIdentifier: String?
    /// A known inactive Space. Active Spaces on all displays have no badge.
    public let otherSpace: OtherSpace?
    public let isMinimized: Bool

    public init(
        id: WindowID,
        pid: Int32,
        appName: String,
        title: String,
        bundleIdentifier: String? = nil,
        otherSpace: OtherSpace? = nil,
        isMinimized: Bool = false
    ) {
        self.id = id
        self.pid = pid
        self.appName = appName
        self.title = title
        self.bundleIdentifier = bundleIdentifier
        self.otherSpace = otherSpace
        self.isMinimized = isMinimized
    }
}
