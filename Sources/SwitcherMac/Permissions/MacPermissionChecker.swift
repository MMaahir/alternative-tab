import AppKit
@preconcurrency import ApplicationServices
import SwitcherCore

@MainActor
public final class MacPermissionChecker: PermissionChecker {
    public init() {}

    public func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    public func promptForAccessibilityAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    public func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        else { return }
        NSWorkspace.shared.open(url)
    }

    /// Reads Screen Recording access. The check can take several milliseconds, so call it off the main thread.
    nonisolated public func isScreenCaptureAllowed() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Asks macOS to show its Screen Recording prompt and add the app to the list in System Settings.
    /// macOS shows the prompt once. Later calls do nothing visible.
    public func requestScreenCaptureAccess() {
        CGRequestScreenCaptureAccess()
    }

    public func openScreenCaptureSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        else { return }
        NSWorkspace.shared.open(url)
    }
}
