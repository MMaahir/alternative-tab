import AppKit
import ApplicationServices
import CoreGraphics
import SwitcherCore

@MainActor
public final class MacWindowCatalog: WindowCatalog {
    private static let metadataInterval: Duration = .seconds(5)
    private var knownWindows: [WindowID: CachedWindow] = [:]
    private var appSnapshots: [pid_t: AppSnapshot] = [:]
    private var refresh: Task<[WindowInfo], any Error>?

    public init() {}

    public func windows() async throws -> [WindowInfo] {
        try WindowAccessibility.requireWindowIdentity()
        try WindowAccessibility.requirePermission()
        if let refresh { return try await refresh.value }

        let task = Task { try await readCatalog() }
        refresh = task
        defer { refresh = nil }
        return try await task.value
    }

    func cachedWindow(for id: WindowID) -> CachedWindow? {
        knownWindows[id]
    }

    private func readCatalog() async throws -> [WindowInfo] {
        let apps = eligibleApps()
        let eligiblePIDs = Set(apps.keys)
        let priorMinimized = minimizedNumbers
        let initial = try await WindowAccessibility.run {
            try Inventory(eligiblePIDs: eligiblePIDs, minimizedNumbers: priorMinimized)
        }
        let byOwner = Dictionary(grouping: initial.windows, by: \.pid)
        let now = ContinuousClock.now

        let didRead = await withTaskGroup(of: AppSnapshot.self) { group in
            for (pid, app) in apps {
                let windows = byOwner[pid] ?? []
                guard !windows.isEmpty || (initial.includesAllSpaces && app.activationPolicy == .regular) else { continue }
                let numbers = Set(windows.map(\.number))
                let visible = Set(windows.filter(\.onScreen).map(\.number))
                let offSpace = Set(windows.filter { initial.otherSpaces[$0.number] != nil }.map(\.number))
                let previous = appSnapshots[pid]
                let inputsChanged = previous?.numbers != numbers || previous?.offSpace != offSpace
                if let previous, !inputsChanged, previous.visible == visible,
                   previous.includesMinimized == initial.includesAllSpaces, now - previous.completedAt < Self.metadataInterval {
                    continue
                }

                group.addTask {
                    let previousDetails = previous?.details ?? [:]
                    let search = inputsChanged ? RemoteSearch() : previous?.search ?? RemoteSearch()
                    let read = try? await WindowAccessibility.run {
                        try Self.readWindows(
                            pid: pid, numbers: numbers, offSpace: offSpace, includeMinimized: initial.includesAllSpaces,
                            previous: previousDetails, search: search
                        )
                    }
                    return AppSnapshot(
                        pid: pid, numbers: numbers, visible: visible, offSpace: offSpace,
                        includesMinimized: initial.includesAllSpaces, completedAt: .now,
                        details: read?.details ?? previousDetails, search: read?.search ?? search
                    )
                }
            }

            let didRead = !group.isEmpty
            for await snapshot in group {
                appSnapshots[snapshot.pid] = snapshot
            }
            return didRead
        }

        // AX reads can outlast a Space change or a window closing.
        let latestApps = didRead ? eligibleApps() : apps
        let latestPIDs = Set(latestApps.keys)
        let currentMinimized = minimizedNumbers
        let latest = didRead
            ? try await WindowAccessibility.run {
                try Inventory(eligiblePIDs: latestPIDs, minimizedNumbers: currentMinimized)
            }
            : initial
        let latestOwners = Set(latest.windows.map(\.pid))
        appSnapshots = appSnapshots.filter { pid, _ in
            latestOwners.contains(pid) || (latest.includesAllSpaces && latestApps[pid]?.activationPolicy == .regular)
        }
        var cache: [WindowID: CachedWindow] = [:]
        var result: [WindowInfo] = []

        func append(_ detail: CachedWindow, pid: pid_t, app: NSRunningApplication, number: CGWindowID) {
            let id = WindowAccessibility.id(pid: pid, number: number)
            guard cache[id] == nil else { return }
            cache[id] = detail
            result.append(WindowInfo(
                id: id, pid: pid, appName: app.localizedName ?? "Process \(pid)", title: detail.title,
                bundleIdentifier: app.bundleIdentifier, otherSpace: latest.otherSpaces[number],
                isMinimized: detail.minimized
            ))
        }

        for window in latest.windows {
            guard let app = latestApps[window.pid], let detail = appSnapshots[window.pid]?.details[window.number],
                  window.onScreen || (latest.includesAllSpaces && (detail.minimized || latest.otherSpaces[window.number] != nil)),
                  latest.includesAllSpaces || !detail.minimized
            else { continue }
            append(detail, pid: window.pid, app: app, number: window.number)
        }

        // AX can publish minimized windows even when WindowServer omits their entries.
        if latest.includesAllSpaces {
            let serverNumbers = Set(latest.windows.map(\.number))
            for pid in latestApps.keys.sorted() {
                guard let app = latestApps[pid], let details = appSnapshots[pid]?.details else { continue }
                for number in details.keys.sorted() where !serverNumbers.contains(number) {
                    guard let detail = details[number], detail.minimized else { continue }
                    append(detail, pid: pid, app: app, number: number)
                }
            }
        }

        knownWindows = cache
        return result
    }

    private var minimizedNumbers: Set<CGWindowID> {
        Set(appSnapshots.values.flatMap { snapshot in
            snapshot.details.compactMap { number, detail in detail.minimized ? number : nil }
        })
    }

    private func eligibleApps() -> [pid_t: NSRunningApplication] {
        let apps = NSWorkspace.shared.runningApplications.filter(\.isEligibleForWindowSwitching)
        return Dictionary(uniqueKeysWithValues: apps.map { ($0.processIdentifier, $0) })
    }

    private struct AppSnapshot: Sendable {
        let pid: pid_t
        let numbers: Set<CGWindowID>
        let visible: Set<CGWindowID>
        let offSpace: Set<CGWindowID>
        let includesMinimized: Bool
        let completedAt: ContinuousClock.Instant
        let details: [CGWindowID: CachedWindow]
        let search: RemoteSearch
    }

    private struct RemoteSearch: Sendable {
        var nextID: UInt64 = 0
        var retryAt: ContinuousClock.Instant = .now
        var retryDelay: Duration = .seconds(5)
    }

    // The worker sets the timeout before publishing the element.
    struct CachedWindow: @unchecked Sendable {
        let title: String
        let minimized: Bool
        let element: AXUIElement
    }

    private struct Inventory: Sendable {
        struct Entry: Sendable {
            let pid: pid_t
            let number: CGWindowID
            let onScreen: Bool
        }

        let windows: [Entry]
        let otherSpaces: [CGWindowID: WindowInfo.OtherSpace]
        let includesAllSpaces: Bool

        init(eligiblePIDs: Set<pid_t>, minimizedNumbers: Set<CGWindowID>) throws {
            let spaces = WindowSpaces()
            let options: CGWindowListOption = spaces == nil ? .optionOnScreenOnly : .optionAll
            guard let entries = CGWindowListCopyWindowInfo(
                options.union(.excludeDesktopElements), kCGNullWindowID
            ) as? [[String: Any]] else {
                throw WindowAdapterError.windowListUnavailable
            }

            windows = entries.compactMap { entry in
                guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                      eligiblePIDs.contains(pid),
                      let number = entry[kCGWindowNumber as String] as? CGWindowID,
                      entry[kCGWindowLayer as String] as? Int == 0,
                      let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                      let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                      !frame.isEmpty
                else { return nil }

                return Entry(pid: pid, number: number, onScreen: spaces == nil || entry[kCGWindowIsOnscreen as String] as? Bool == true)
            }
            var otherSpaces: [CGWindowID: WindowInfo.OtherSpace] = [:]
            if let spaces {
                let visible = windows.lazy.filter(\.onScreen).map(\.number)
                let offScreen = windows.lazy.filter { !$0.onScreen }.map(\.number)
                let candidates = minimizedNumbers.subtracting(visible).union(offScreen)
                for number in candidates {
                    otherSpaces[number] = spaces.otherSpace(for: number)
                }
            }
            self.otherSpaces = otherSpaces
            includesAllSpaces = spaces != nil
        }
    }

    nonisolated private static func readWindows(
        pid: pid_t, numbers: Set<CGWindowID>, offSpace: Set<CGWindowID>, includeMinimized: Bool,
        previous: [CGWindowID: CachedWindow], search: RemoteSearch
    ) throws -> (details: [CGWindowID: CachedWindow], search: RemoteSearch) {
        let deadline = ContinuousClock.now + .milliseconds(500)
        let app = WindowAccessibility.application(pid: pid)
        var details: [CGWindowID: CachedWindow] = [:]
        var inspected: Set<CGWindowID> = []

        func inspect(_ element: AXUIElement, number: CGWindowID) throws {
            if let metadata = try WindowAccessibility.standardWindowDetails(element),
               numbers.contains(number) || (includeMinimized && metadata.minimized) {
                details[number] = CachedWindow(title: metadata.title, minimized: metadata.minimized, element: element)
            }
        }

        for element in try WindowAccessibility.windows(of: app, includeMainAndFocused: !offSpace.isEmpty) {
            guard ContinuousClock.now < deadline else { throw WindowAdapterError.accessibilityRequestFailed(.cannotComplete) }
            WindowAccessibility.setTimeout(element)
            guard let number = try WindowAccessibility.windowNumber(element),
                  numbers.contains(number) || includeMinimized,
                  inspected.insert(number).inserted
            else { continue }
            try inspect(element, number: number)
        }

        var missing = offSpace.subtracting(inspected)
        for number in missing {
            guard ContinuousClock.now < deadline else { throw WindowAdapterError.accessibilityRequestFailed(.cannotComplete) }
            guard let cached = previous[number],
                  try WindowAccessibility.windowNumber(cached.element) == number
            else { continue }
            try inspect(cached.element, number: number)
            if details[number] != nil { missing.remove(number) }
        }

        var search = missing.contains(where: { previous[$0] != nil }) ? RemoteSearch() : search
        if !missing.isEmpty, ContinuousClock.now >= search.retryAt {
            let scanDeadline = min(deadline, ContinuousClock.now + .milliseconds(25))
            let remainingBeforeScan = missing.count
            while !missing.isEmpty, ContinuousClock.now < scanDeadline {
                let elementID = search.nextID
                search.nextID &+= 1
                guard let candidate = WindowAccessibility.remoteWindow(pid: pid, elementID: elementID) else { continue }
                WindowAccessibility.setTimeout(candidate)
                do {
                    guard let number = try WindowAccessibility.windowNumber(candidate), missing.contains(number) else { continue }
                    try inspect(candidate, number: number)
                    if details[number] != nil { missing.remove(number) }
                } catch {
                    // Keep the public AX results when the optional remote scan times out.
                    search.nextID = elementID
                    break
                }
            }
            // Back off when consecutive scans make no progress. New window IDs restart the search.
            search.retryAt = ContinuousClock.now + search.retryDelay
            search.retryDelay = missing.count < remainingBeforeScan ? .seconds(5) : min(search.retryDelay * 3, .seconds(60))
        }
        return (details, search)
    }
}
