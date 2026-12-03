import AppKit

extension NSRunningApplication {
    var isEligibleForWindowSwitching: Bool {
        processIdentifier != ProcessInfo.processInfo.processIdentifier
            && !isTerminated
            && activationPolicy != .prohibited
            && bundleIdentifier != "com.apple.dock"
    }
}
