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
        let target = try findWindow(window, in: app, cached: cached)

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
    ) throws -> AXUIElement {
        if let cached, cached.info.pid == window.pid,
           let number = try? WindowAccessibility.windowNumber(cached.element),
           WindowAccessibility.id(pid: window.pid, number: number) == window.id {
            return cached.element
        }

        let target = try WindowAccessibility.windows(of: app).first { element in
            WindowAccessibility.setTimeout(element)
            guard let number = try WindowAccessibility.windowNumber(element) else { return false }
            return WindowAccessibility.id(pid: window.pid, number: number) == window.id
        }
        guard let target else { throw WindowAdapterError.windowUnavailable(window.id) }
        return target
    }
}
