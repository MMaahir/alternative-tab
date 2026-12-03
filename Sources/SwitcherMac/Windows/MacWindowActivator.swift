import AppKit
import ApplicationServices
import SwitcherCore
import Synchronization

@MainActor
public final class MacWindowActivator: WindowActivator {
    private struct Request {
        let window: WindowInfo
        let generation: UInt64
        let completion: CheckedContinuation<Void, any Error>
    }

    private let catalog: MacWindowCatalog
    private let activationGeneration = Atomic<UInt64>(0)
    private var pending: Request?
    private var isActivating = false

    public init(catalog: MacWindowCatalog) {
        self.catalog = catalog
    }

    public func activate(_ window: WindowInfo) async throws {
        try Task.checkCancellation()
        let generation = activationGeneration.wrappingAdd(1, ordering: .relaxed).newValue
        try await withCheckedThrowingContinuation { completion in
            pending?.completion.resume(throwing: CancellationError())
            pending = Request(window: window, generation: generation, completion: completion)
            guard !isActivating else { return }
            isActivating = true
            Task { await processRequests() }
        }
    }

    private func processRequests() async {
        while let request = pending {
            pending = nil
            do {
                try await performActivation(request.window, generation: request.generation)
                request.completion.resume()
            } catch {
                let isSuperseded = activationGeneration.load(ordering: .relaxed) != request.generation
                request.completion.resume(throwing: isSuperseded ? CancellationError() : error)
            }
        }
        isActivating = false
    }

    private func performActivation(_ window: WindowInfo, generation: UInt64) async throws {
        try WindowAccessibility.requireWindowIdentity()
        try WindowAccessibility.requirePermission()
        guard let runningApp = NSRunningApplication(processIdentifier: window.pid),
              !runningApp.isTerminated,
              runningApp.bundleIdentifier == window.bundleIdentifier || window.bundleIdentifier == nil
        else { throw WindowAdapterError.windowUnavailable(window.id) }

        let cached = catalog.cachedWindow(for: window.id)
        try await WindowAccessibility.run {
            try Self.activate(window, in: runningApp, cached: cached, isSuperseded: {
                self.activationGeneration.load(ordering: .relaxed) != generation
            })
        }
    }

    nonisolated private static func activate(
        _ window: WindowInfo, in runningApp: NSRunningApplication, cached: MacWindowCatalog.CachedWindow?,
        isSuperseded: () -> Bool
    ) throws {
        let app = WindowAccessibility.application(pid: window.pid)
        let (target, number) = try findWindow(window, in: app, cached: cached)
        let isOnAnotherSpace = WindowSpaces()?.otherSpace(for: number) != nil
        let wasMinimized = try WindowAccessibility.attribute(kAXMinimizedAttribute, of: target) as? Bool == true
        if wasMinimized {
            let restored = AXUIElementSetAttributeValue(target, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            guard restored == .success else { throw WindowAdapterError.accessibilityRequestFailed(restored) }
        }

        guard !isSuperseded() else { throw CancellationError() }
        if isOnAnotherSpace, !WindowSpaces.frontWindow(number, pid: window.pid) {
            throw WindowAdapterError.couldNotFocus(window.id)
        }

        // Raising the window can start the transition for an already active app.
        let deadline = ContinuousClock.now + .seconds(1)
        let canRetry = isOnAnotherSpace || wasMinimized
        while true {
            guard !isSuperseded() else { throw CancellationError() }
            do {
                if try raiseAndCheckFocus(target, number: number, app: app, runningApp: runningApp, id: window.id),
                   !isOnAnotherSpace || WindowSpaces()?.otherSpace(for: number) == nil {
                    return
                }
            } catch WindowAdapterError.accessibilityRequestFailed(.cannotComplete)
                where canRetry && ContinuousClock.now < deadline {
                // A restoring window can stop answering AX during the animation.
            }
            guard canRetry, ContinuousClock.now < deadline else {
                throw WindowAdapterError.couldNotFocus(window.id)
            }
            Thread.sleep(forTimeInterval: 0.075)
            guard !isSuperseded() else { throw CancellationError() }
        }
    }

    nonisolated private static func raiseAndCheckFocus(
        _ target: AXUIElement, number: CGWindowID, app: AXUIElement, runningApp: NSRunningApplication, id: WindowID
    ) throws -> Bool {
        // Pick the main window before app activation, then raise and focus it.
        AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
        if try WindowAccessibility.attribute(kAXFrontmostAttribute, of: app) as? Bool != true {
            let requestedActivation = runningApp.activate(options: [])
            let madeFrontmost = AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            guard requestedActivation || madeFrontmost == .success else { return false }
        }

        let raised = AXUIElementPerformAction(target, kAXRaiseAction as CFString)
        guard raised != .invalidUIElement else { throw WindowAdapterError.windowUnavailable(id) }
        guard raised == .success else { throw WindowAdapterError.accessibilityRequestFailed(raised) }

        // Some windows expose these attributes as read-only. Verify the result below.
        AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, target)
        AXUIElementSetAttributeValue(target, kAXFocusedAttribute as CFString, kCFBooleanTrue)

        guard let focused = try WindowAccessibility.focusedWindow(of: app),
              try WindowAccessibility.windowNumber(focused) == number else { return false }
        return try WindowAccessibility.attribute(kAXFrontmostAttribute, of: app) as? Bool == true
    }

    nonisolated private static func findWindow(
        _ window: WindowInfo, in app: AXUIElement, cached: MacWindowCatalog.CachedWindow?
    ) throws -> (AXUIElement, CGWindowID) {
        if let cached,
           let number = try? WindowAccessibility.windowNumber(cached.element),
           WindowAccessibility.id(pid: window.pid, number: number) == window.id {
            return (cached.element, number)
        }

        for element in try WindowAccessibility.windows(of: app) {
            WindowAccessibility.setTimeout(element)
            if let number = try WindowAccessibility.windowNumber(element),
               WindowAccessibility.id(pid: window.pid, number: number) == window.id {
                return (element, number)
            }
        }
        throw WindowAdapterError.windowUnavailable(window.id)
    }
}
