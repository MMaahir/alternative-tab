import AppKit
import ApplicationServices
import SwitcherCore

@MainActor
public final class MacWindowActivator: WindowActivator {
    private struct Request {
        let window: WindowInfo
        let completion: CheckedContinuation<Void, any Error>
    }

    private let catalog: MacWindowCatalog
    private var pending: Request?
    private var isActivating = false

    public init(catalog: MacWindowCatalog) {
        self.catalog = catalog
    }

    public func activate(_ window: WindowInfo) async throws {
        try Task.checkCancellation()
        try await withCheckedThrowingContinuation { completion in
            pending?.completion.resume(throwing: CancellationError())
            pending = Request(window: window, completion: completion)
            guard !isActivating else { return }
            isActivating = true
            Task { await processRequests() }
        }
    }

    private func processRequests() async {
        while let request = pending {
            pending = nil
            do {
                try await performActivation(request.window)
                request.completion.resume()
            } catch {
                request.completion.resume(throwing: error)
            }
        }
        isActivating = false
    }

    private func performActivation(_ window: WindowInfo) async throws {
        try WindowAccessibility.requireWindowIdentity()
        try WindowAccessibility.requirePermission()
        guard let runningApp = NSRunningApplication(processIdentifier: window.pid),
              !runningApp.isTerminated,
              runningApp.bundleIdentifier == window.bundleIdentifier || window.bundleIdentifier == nil
        else { throw WindowAdapterError.windowUnavailable(window.id) }

        let cached = catalog.cachedWindow(for: window.id)
        try await WindowAccessibility.run {
            try Self.activate(window, in: runningApp, cached: cached)
        }
    }

    nonisolated private static func activate(
        _ window: WindowInfo, in runningApp: NSRunningApplication, cached: MacWindowCatalog.CachedWindow?
    ) throws {
        let app = WindowAccessibility.application(pid: window.pid)
        let (target, number) = try findWindow(window, in: app, cached: cached)
        let isOnAnotherSpace = WindowSpaces()?.otherSpace(for: number) != nil
        if try WindowAccessibility.attribute(kAXMinimizedAttribute, of: target) as? Bool == true {
            let restored = AXUIElementSetAttributeValue(target, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            guard restored == .success else { throw WindowAdapterError.accessibilityRequestFailed(restored) }
        }

        if isOnAnotherSpace {
            guard WindowSpaces.frontWindow(number, pid: window.pid) else {
                throw WindowAdapterError.couldNotFocus(window.id)
            }

            // The window server starts a Space transition before AX can raise the target.
            let deadline = ContinuousClock.now + .seconds(1)
            while WindowSpaces()?.otherSpace(for: number) != nil {
                guard ContinuousClock.now < deadline else { throw WindowAdapterError.couldNotFocus(window.id) }
                Thread.sleep(forTimeInterval: 0.025)
            }
        }

        // Pick the main window before app activation, then raise and focus it.
        AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
        if !runningApp.isActive {
            let requestedActivation = runningApp.activate(options: [])
            let madeFrontmost = AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            guard requestedActivation || madeFrontmost == .success else {
                throw WindowAdapterError.couldNotFocus(window.id)
            }
        }

        let raised = AXUIElementPerformAction(target, kAXRaiseAction as CFString)
        guard raised != .invalidUIElement else { throw WindowAdapterError.windowUnavailable(window.id) }
        guard raised == .success else { throw WindowAdapterError.accessibilityRequestFailed(raised) }

        // Some windows expose these attributes as read-only. Verify the result below.
        AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, target)
        AXUIElementSetAttributeValue(target, kAXFocusedAttribute as CFString, kCFBooleanTrue)

        guard let focused = try WindowAccessibility.focusedWindow(of: app),
              let number = try WindowAccessibility.windowNumber(focused),
              WindowAccessibility.id(pid: window.pid, number: number) == window.id,
              try WindowAccessibility.attribute(kAXFrontmostAttribute, of: app) as? Bool == true
        else { throw WindowAdapterError.couldNotFocus(window.id) }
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
