import AppKit
import CoreGraphics
import SwitcherCore

@MainActor
public final class MacWindowCatalog: WindowCatalog {
    private var knownWindows: [WindowID: WindowInfo] = [:]
    private var refresh: Task<[WindowInfo], any Error>?

    public init() {}

    public func currentSpaceWindows() async throws -> [WindowInfo] {
        try WindowAccessibility.requireWindowIdentity()
        try WindowAccessibility.requirePermission()
        if let refresh { return try await refresh.value }

        let refresh = Task { try await readCurrentSpace() }
        self.refresh = refresh
        defer { self.refresh = nil }
        return try await refresh.value
    }

    private func readCurrentSpace() async throws -> [WindowInfo] {
        let initialWindows = try await WindowAccessibility.run {
            try Self.windowList(options: .optionAll)
        }

        let windowsByOwner = Dictionary(grouping: initialWindows.filter(\.isOnScreen), by: \.pid)
        var updatedWindows = knownWindows
        await withTaskGroup(of: AppRead?.self) { group in
            for (pid, windows) in windowsByOwner {
                guard let app = NSRunningApplication(processIdentifier: pid),
                      app.isEligibleForWindowSwitching
                else { continue }

                let name = app.localizedName ?? "Process \(pid)"
                let bundleIdentifier = app.bundleIdentifier
                let numbers = Set(windows.map(\.number))
                let checkedIDs = windows.map(\.id)
                group.addTask {
                    // Read each app independently so an AX timeout only interrupts that app.
                    try? await WindowAccessibility.run {
                        guard let details = try Self.readWindows(
                            pid: pid, name: name, bundleIdentifier: bundleIdentifier, numbers: numbers
                        ) else { return nil }
                        return AppRead(checkedIDs: checkedIDs, details: details)
                    }
                }
            }

            for await read in group {
                guard let read else { continue }
                for id in read.checkedIDs {
                    updatedWindows.removeValue(forKey: id)
                }
                updatedWindows.merge(read.details) { _, current in current }
            }
        }

        // The active Space can change during AX reads. Use the latest on-screen order.
        // Keep cached details for windows on other Spaces until those windows close.
        let visibleWindows = try await WindowAccessibility.run {
            try Self.windowList(options: .optionOnScreenOnly)
        }
        let openIDs = Set(initialWindows.map(\.id)).union(visibleWindows.map(\.id))
        knownWindows = updatedWindows.filter { openIDs.contains($0.key) }
        let eligiblePIDs = Set(visibleWindows.map(\.pid)).filter { pid in
            NSRunningApplication(processIdentifier: pid)?.isEligibleForWindowSwitching == true
        }
        return visibleWindows.compactMap { eligiblePIDs.contains($0.pid) ? knownWindows[$0.id] : nil }
    }

    private struct AppRead: Sendable {
        let checkedIDs: [WindowID]
        let details: [WindowID: WindowInfo]
    }

    private struct ServerWindow: Sendable {
        let pid: pid_t
        let number: CGWindowID
        let isOnScreen: Bool

        var id: WindowID { WindowAccessibility.id(pid: pid, number: number) }
    }

    nonisolated private static func windowList(options: CGWindowListOption) throws -> [ServerWindow] {
        let options = options.union(.excludeDesktopElements)
        guard let entries = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            throw WindowAdapterError.windowListUnavailable
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        return entries.compactMap { entry in
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  pid != ownPID,
                  let number = entry[kCGWindowNumber as String] as? CGWindowID,
                  entry[kCGWindowLayer as String] as? Int == 0,
                  let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  !frame.isEmpty
            else { return nil }

            return ServerWindow(
                pid: pid, number: number, isOnScreen: entry[kCGWindowIsOnscreen as String] as? Bool == true
            )
        }
    }

    nonisolated private static func readWindows(
        pid: pid_t, name: String, bundleIdentifier: String?, numbers: Set<CGWindowID>
    ) throws -> [WindowID: WindowInfo]? {
        let deadline = ContinuousClock.now + .milliseconds(500)
        let app = WindowAccessibility.application(pid: pid)
        var remaining = numbers
        var result: [WindowID: WindowInfo] = [:]
        for element in try WindowAccessibility.windows(of: app) {
            guard !remaining.isEmpty else { break }
            guard ContinuousClock.now < deadline else { return nil }
            WindowAccessibility.setTimeout(element)
            guard let number = try WindowAccessibility.windowNumber(element),
                  remaining.remove(number) != nil
            else { continue }

            guard ContinuousClock.now < deadline else { return nil }
            guard let title = try WindowAccessibility.standardWindowTitle(element) else { continue }
            let id = WindowAccessibility.id(pid: pid, number: number)
            result[id] = WindowInfo(
                id: id, pid: pid, appName: name, title: title, bundleIdentifier: bundleIdentifier
            )
        }
        return result
    }
}
