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
    public let id: WindowID
    public let pid: Int32
    public let appName: String
    public let title: String
    public let bundleIdentifier: String?

    public init(
        id: WindowID,
        pid: Int32,
        appName: String,
        title: String,
        bundleIdentifier: String? = nil
    ) {
        self.id = id
        self.pid = pid
        self.appName = appName
        self.title = title
        self.bundleIdentifier = bundleIdentifier
    }
}
