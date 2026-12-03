import SwitcherCore

/// Creates window fixtures for tests and previews.
public enum SampleWindow {
    public static func make(
        id: String,
        title: String = "Window",
        appName: String = "Example",
        pid: Int32 = 1,
        bundleIdentifier: String? = nil
    ) -> WindowInfo {
        WindowInfo(
            id: WindowID(rawValue: id),
            pid: pid,
            appName: appName,
            title: title,
            bundleIdentifier: bundleIdentifier
        )
    }
}
