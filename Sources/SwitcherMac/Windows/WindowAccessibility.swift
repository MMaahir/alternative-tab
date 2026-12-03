import ApplicationServices
import CoreGraphics
import Darwin
import Dispatch
import Foundation
import SwitcherCore

enum WindowAdapterError: LocalizedError {
    case accessibilityPermissionRequired
    case windowIdentityUnsupported
    case windowListUnavailable
    case windowUnavailable(WindowID)
    case couldNotFocus(WindowID)
    case accessibilityRequestFailed(AXError)

    var errorDescription: String? {
        switch self {
        case .accessibilityPermissionRequired:
            "Enable Accessibility in System Settings > Privacy & Security > Accessibility."
        case .windowIdentityUnsupported:
            "This version of macOS does not provide the Accessibility API needed to identify windows."
        case .windowListUnavailable:
            "Could not read the current Space's window list."
        case .windowUnavailable(let id):
            "Window \(id.rawValue) is no longer available."
        case .couldNotFocus(let id):
            "Could not focus window \(id.rawValue)."
        case .accessibilityRequestFailed(let error):
            "The Accessibility request failed (error \(error.rawValue))."
        }
    }
}

enum WindowAccessibility {
    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    // Keep the image open for the lifetime of the cached function pointer.
    private static let getWindow: GetWindow? = {
        let path = "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices"
        guard let image = dlopen(path, RTLD_LAZY | RTLD_LOCAL) else { return nil }
        guard let symbol = dlsym(image, "_AXUIElementGetWindow") else {
            dlclose(image)
            return nil
        }
        return unsafeBitCast(symbol, to: GetWindow.self)
    }()

    static func requireWindowIdentity() throws {
        guard getWindow != nil else { throw WindowAdapterError.windowIdentityUnsupported }
    }

    static func requirePermission() throws {
        guard AXIsProcessTrusted() else {
            throw WindowAdapterError.accessibilityPermissionRequired
        }
    }

    static func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result(catching: work))
            }
        }
    }

    static func application(pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        setTimeout(app)
        return app
    }

    static func setTimeout(_ element: AXUIElement) {
        AXUIElementSetMessagingTimeout(element, 0.25)
    }

    static func id(pid: pid_t, number: CGWindowID) -> WindowID {
        WindowID(rawValue: "\(pid):\(number)")
    }

    static func windowNumber(_ element: AXUIElement) throws -> CGWindowID? {
        guard let getWindow else { throw WindowAdapterError.windowIdentityUnsupported }
        var number: CGWindowID = 0
        let result = getWindow(element, &number)
        try checkConnection(result)
        return result == .success && number != 0 ? number : nil
    }

    static func attribute(_ name: String, of element: AXUIElement) throws -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        try checkConnection(result)
        return result == .success ? value : nil
    }

    static func windows(of app: AXUIElement) throws -> [AXUIElement] {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        guard result == .success else { throw WindowAdapterError.accessibilityRequestFailed(result) }
        guard let windows = value as? [AXUIElement] else {
            throw WindowAdapterError.accessibilityRequestFailed(.failure)
        }
        return windows
    }

    static func standardWindowTitle(_ window: AXUIElement) throws -> String? {
        let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXMinimizedAttribute, kAXTitleAttribute]
        var rawValues: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(window, attributes as CFArray, [], &rawValues)
        guard result == .success else { throw WindowAdapterError.accessibilityRequestFailed(result) }
        guard let values = rawValues as? [Any], values.count == attributes.count else {
            throw WindowAdapterError.accessibilityRequestFailed(.failure)
        }
        for value in values {
            let rawValue = value as CFTypeRef
            guard CFGetTypeID(rawValue) == AXValueGetTypeID() else { continue }
            var error = AXError.success
            if AXValueGetValue(rawValue as! AXValue, .axError, &error) {
                try checkConnection(error)
            }
        }
        guard values[0] as? String == kAXWindowRole,
              values[1] as? String == kAXStandardWindowSubrole,
              values[2] as? Bool != true
        else { return nil }

        return values[3] as? String ?? ""
    }

    static func focusedWindow(of app: AXUIElement) throws -> AXUIElement? {
        guard let value = try attribute(kAXFocusedWindowAttribute, of: app),
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }

        let window = value as! AXUIElement
        setTimeout(window)
        return window
    }

    private static func checkConnection(_ result: AXError) throws {
        if result == .cannotComplete || result == .apiDisabled {
            throw WindowAdapterError.accessibilityRequestFailed(result)
        }
    }
}
