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

    private var spaceCache: WindowSpaces.Cache?
    private var spaceRevision = 0
    private var workspaceObservers: [any NSObjectProtocol] = []
    private var displayObserver: (any NSObjectProtocol)?
    private var appCache: (apps: [pid_t: EligibleApp], expiresAt: ContinuousClock.Instant)?

    public init() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(workspace.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidateSpaces() }
        })
        for name in [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
        ] {
            workspaceObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appCache = nil }
            })
        }
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.invalidateSpaces() }
        }
    }

    isolated deinit {
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
    }

    private func invalidateSpaces() {
        spaceCache = nil
        spaceRevision += 1
    }

    private func readInventory(eligiblePIDs: Set<pid_t>, minimizedNumbers: Set<CGWindowID>) async throws -> Inventory {
        let revision = spaceRevision
        let cached = spaceCache
        let (inventory, updated) = try await WindowAccessibility.run {
            var cache = cached.flatMap { $0.expiresAt > .now ? $0 : nil } ?? WindowSpaces.Cache()
            let inventory = try Inventory(eligiblePIDs: eligiblePIDs, minimizedNumbers: minimizedNumbers, cache: &cache)
            return (inventory, cache)
        }
        if revision == spaceRevision { spaceCache = updated }
        return inventory
    }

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
        let initial = try await readInventory(eligiblePIDs: eligiblePIDs, minimizedNumbers: priorMinimized)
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
                   previous.includesMinimized == initial.includesAllSpaces {
                    let metadataDue = (!visible.isEmpty || !previous.details.isEmpty)
                        && now - previous.completedAt >= Self.metadataInterval
                    let searchDue = previous.search.canContinue(at: now)
                    guard metadataDue || searchDue else { continue }
                }

                let previousDetails = previous?.details ?? [:]
                var search = previous?.search ?? RemoteSearch()
                search.rejected.formIntersection(numbers)
                if offSpace.subtracting(previous?.offSpace ?? []).contains(where: {
                    previousDetails[$0] == nil && !search.rejected.contains($0)
                }) {
                    search.nextID = 0
                    search.retryAt = now
                    search.retryDelay = .seconds(5)
                    search.hasMissingWindows = true
                }
                let currentSearch = search
                group.addTask {
                    let read = try? await WindowAccessibility.run {
                        try Self.readWindows(
                            pid: pid, numbers: numbers, offSpace: offSpace, includeMinimized: initial.includesAllSpaces,
                            previous: previousDetails, search: currentSearch
                        )
                    }
                    var fallbackSearch = currentSearch
                    fallbackSearch.retryAt = max(currentSearch.retryAt, ContinuousClock.now + .seconds(5))
                    return AppSnapshot(
                        pid: pid, numbers: numbers, visible: visible, offSpace: offSpace,
                        includesMinimized: initial.includesAllSpaces, completedAt: .now,
                        details: read?.details ?? previousDetails, search: read?.search ?? fallbackSearch
                    )
                }
            }

            let didRead = !group.isEmpty
            for await snapshot in group {
                appSnapshots[snapshot.pid] = snapshot
            }
            return didRead
        }

        // Use the same inventory for metadata-only refreshes.
        let latestApps = appCache == nil ? eligibleApps() : apps
        let currentMinimized = didRead ? minimizedNumbers : priorMinimized
        let axOnlyMinimized = currentMinimized.subtracting(priorMinimized)
            .subtracting(initial.windows.lazy.map(\.number))
        let latest = spaceCache == nil || !axOnlyMinimized.isEmpty
            ? try await readInventory(eligiblePIDs: Set(latestApps.keys), minimizedNumbers: currentMinimized)
            : initial
        let latestOwners = Set(latest.windows.map(\.pid))
        appSnapshots = appSnapshots.filter { pid, _ in
            latestOwners.contains(pid) || (latest.includesAllSpaces && latestApps[pid]?.activationPolicy == .regular)
        }
        var cache: [WindowID: CachedWindow] = [:]
        var result: [WindowInfo] = []

        func append(_ detail: CachedWindow, pid: pid_t, app: EligibleApp, number: CGWindowID) {
            let id = WindowAccessibility.id(pid: pid, number: number)
            guard cache[id] == nil else { return }
            cache[id] = detail
            result.append(WindowInfo(
                id: id, pid: pid, appName: app.name, title: detail.title,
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

    private func eligibleApps() -> [pid_t: EligibleApp] {
        if let appCache, appCache.expiresAt > .now { return appCache.apps }

        // Fetching NSRunningApplication properties can call LaunchServices for each app.
        let entries = NSWorkspace.shared.runningApplications.compactMap { app -> (pid_t, EligibleApp)? in
            guard app.isEligibleForWindowSwitching else { return nil }
            let pid = app.processIdentifier
            return (pid, EligibleApp(
                name: app.localizedName ?? "Process \(pid)",
                bundleIdentifier: app.bundleIdentifier,
                activationPolicy: app.activationPolicy
            ))
        }
        let apps = Dictionary(entries, uniquingKeysWith: { first, _ in first })
        appCache = (apps, .now + .seconds(30))
        return apps
    }

    private struct EligibleApp {
        let name: String
        let bundleIdentifier: String?
        let activationPolicy: NSApplication.ActivationPolicy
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
        static let limit: UInt64 = 1_000
        var nextID: UInt64 = 0
        var retryAt: ContinuousClock.Instant = .now
        var retryDelay: Duration = .seconds(5)
        var rejected: Set<CGWindowID> = []
        var hasMissingWindows = false

        func canContinue(at now: ContinuousClock.Instant) -> Bool {
            hasMissingWindows && nextID < Self.limit && now >= retryAt
        }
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

        init(eligiblePIDs: Set<pid_t>, minimizedNumbers: Set<CGWindowID>, cache: inout WindowSpaces.Cache) throws {
            let includesAllSpaces = cache.includesAllSpaces
            let options: CGWindowListOption = includesAllSpaces ? .optionAll : .optionOnScreenOnly
            guard let entries = CGWindowListCopyWindowInfo(
                options.union(.excludeDesktopElements), kCGNullWindowID
            ) as? [NSDictionary] else {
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

                return Entry(pid: pid, number: number, onScreen: !includesAllSpaces || entry[kCGWindowIsOnscreen as String] as? Bool == true)
            }
            let visible = windows.lazy.filter(\.onScreen).map(\.number)
            let offScreen = windows.lazy.filter { !$0.onScreen }.map(\.number)
            otherSpaces = cache.otherSpaces(for: minimizedNumbers.union(offScreen).subtracting(visible))
            self.includesAllSpaces = includesAllSpaces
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
        var search = search

        func inspect(_ element: AXUIElement, number: CGWindowID) throws {
            if let metadata = try WindowAccessibility.standardWindowDetails(element),
               numbers.contains(number) || (includeMinimized && metadata.minimized) {
                details[number] = CachedWindow(title: metadata.title, minimized: metadata.minimized, element: element)
                search.rejected.remove(number)
            } else if offSpace.contains(number) {
                search.rejected.insert(number)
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

        var missing = offSpace.subtracting(inspected).subtracting(search.rejected)
        for number in missing {
            guard ContinuousClock.now < deadline else { throw WindowAdapterError.accessibilityRequestFailed(.cannotComplete) }
            guard let cached = previous[number],
                  try WindowAccessibility.windowNumber(cached.element) == number
            else { continue }
            try inspect(cached.element, number: number)
            missing.remove(number)
        }

        search.hasMissingWindows = !missing.isEmpty
        if search.canContinue(at: .now) {
            let scanDeadline = min(deadline, ContinuousClock.now + .milliseconds(25))
            let remainingBeforeScan = missing.count
            while !missing.isEmpty, search.nextID < RemoteSearch.limit, ContinuousClock.now < scanDeadline {
                let elementID = search.nextID
                search.nextID += 1
                guard let candidate = WindowAccessibility.remoteWindow(pid: pid, elementID: elementID) else { continue }
                WindowAccessibility.setTimeout(candidate)
                do {
                    guard let number = try WindowAccessibility.windowNumber(candidate),
                          missing.contains(number),
                          try WindowAccessibility.attribute(kAXRoleAttribute, of: candidate) as? String == kAXWindowRole
                    else { continue }
                    try inspect(candidate, number: number)
                    missing.remove(number)
                } catch {
                    // Keep the public AX results when the optional remote scan times out.
                    break
                }
            }
            // Back off when consecutive scans make no progress. New window IDs restart the search.
            search.retryAt = ContinuousClock.now + search.retryDelay
            search.retryDelay = missing.count < remainingBeforeScan ? .seconds(5) : min(search.retryDelay * 3, .seconds(60))
        }
        search.hasMissingWindows = !missing.isEmpty
        return (details, search)
    }
}
