import AppKit
import ApplicationServices
import CoreGraphics
import SwitcherCore

@MainActor
public final class MacWindowCatalog: WindowCatalog {
    private static let fallbackInterval: Duration = .seconds(5)
    private static var knownWindows: [WindowID: CachedWindow] = [:]
    private static var successfulReads: [pid_t: AppSnapshot] = [:]
    private static var refresh: Task<[WindowInfo], any Error>?

    public init() {}

    public func currentSpaceWindows() async throws -> [WindowInfo] {
        try WindowAccessibility.requireWindowIdentity()
        try WindowAccessibility.requirePermission()
        if let refresh = Self.refresh { return try await refresh.value }

        let refresh = Task { try await Self.readCurrentSpace() }
        Self.refresh = refresh
        defer { Self.refresh = nil }
        return try await refresh.value
    }

    static func cachedWindow(for id: WindowID) -> CachedWindow? {
        knownWindows[id]
    }

    private static func readCurrentSpace() async throws -> [WindowInfo] {
        let initialWindows = try await WindowAccessibility.run {
            try Self.windowList(options: .optionOnScreenOnly)
        }

        let windowsByOwner = Dictionary(grouping: initialWindows, by: \.pid)
        var updatedWindows = knownWindows
        var updatedReads = successfulReads
        let now = ContinuousClock.now
        let didRead = await withTaskGroup(of: AppRead?.self) { group in
            for (pid, windows) in windowsByOwner {
                guard let app = NSRunningApplication(processIdentifier: pid),
                      app.isEligibleForWindowSwitching
                else { continue }

                let numbers = Set(windows.map(\.number))
                if let previous = successfulReads[pid],
                   previous.numbers == numbers,
                   now - previous.completedAt < fallbackInterval {
                    continue
                }

                let name = app.localizedName ?? "Process \(pid)"
                let bundleIdentifier = app.bundleIdentifier
                let checkedIDs = windows.map(\.id)
                group.addTask {
                    // Read each app independently so an AX timeout only interrupts that app.
                    try? await WindowAccessibility.run {
                        guard let details = try Self.readWindows(
                            pid: pid, name: name, bundleIdentifier: bundleIdentifier, numbers: numbers
                        ) else { return nil }
                        return AppRead(
                            pid: pid,
                            snapshot: AppSnapshot(numbers: numbers, completedAt: .now),
                            checkedIDs: checkedIDs,
                            details: details
                        )
                    }
                }
            }

            let didRead = !group.isEmpty
            for await read in group {
                guard let read else { continue }
                updatedReads[read.pid] = read.snapshot
                for id in read.checkedIDs {
                    updatedWindows.removeValue(forKey: id)
                }
                updatedWindows.merge(read.details) { _, current in current }
            }
            return didRead
        }

        // The active Space can change during AX reads. Use the latest on-screen order.
        var visibleWindows = initialWindows
        if didRead {
            visibleWindows = try await WindowAccessibility.run {
                try Self.windowList(options: .optionOnScreenOnly)
            }
        }

        // Check for off-screen windows only when a cached ID is missing.
        var openIDs = Set(visibleWindows.map(\.id))
        if updatedWindows.keys.contains(where: { !openIDs.contains($0) }) {
            let allIDs = try await WindowAccessibility.run {
                try Set(Self.windowList(options: .optionAll).map(\.id))
            }
            openIDs.formUnion(allIDs)
        }
        let eligiblePIDs = Set(visibleWindows.map(\.pid)).union(updatedWindows.values.map(\.info.pid)).filter { pid in
            NSRunningApplication(processIdentifier: pid)?.isEligibleForWindowSwitching == true
        }
        knownWindows = updatedWindows.filter { openIDs.contains($0.key) && eligiblePIDs.contains($0.value.info.pid) }

        // Refresh again if the visible IDs changed while Accessibility was reading.
        let visibleByOwner = Dictionary(grouping: visibleWindows, by: \.pid)
        successfulReads = updatedReads.filter { pid, snapshot in
            guard eligiblePIDs.contains(pid), let windows = visibleByOwner[pid] else { return false }
            return snapshot.numbers == Set(windows.map(\.number))
        }
        return visibleWindows.compactMap { knownWindows[$0.id]?.info }
    }

    private struct AppSnapshot: Sendable {
        let numbers: Set<CGWindowID>
        let completedAt: ContinuousClock.Instant
    }

    private struct AppRead: Sendable {
        let pid: pid_t
        let snapshot: AppSnapshot
        let checkedIDs: [WindowID]
        let details: [WindowID: CachedWindow]
    }

    // The worker sets the timeout before publishing the element.
    struct CachedWindow: @unchecked Sendable {
        let info: WindowInfo
        let element: AXUIElement
    }

    private struct ServerWindow: Sendable {
        let pid: pid_t
        let number: CGWindowID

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

            return ServerWindow(pid: pid, number: number)
        }
    }

    nonisolated private static func readWindows(
        pid: pid_t, name: String, bundleIdentifier: String?, numbers: Set<CGWindowID>
    ) throws -> [WindowID: CachedWindow]? {
        let deadline = ContinuousClock.now + .milliseconds(500)
        let app = WindowAccessibility.application(pid: pid)
        var remaining = numbers
        var result: [WindowID: CachedWindow] = [:]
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
            let info = WindowInfo(id: id, pid: pid, appName: name, title: title, bundleIdentifier: bundleIdentifier)
            result[id] = CachedWindow(info: info, element: element)
        }
        guard ContinuousClock.now < deadline else { return nil }
        return result
    }
}
