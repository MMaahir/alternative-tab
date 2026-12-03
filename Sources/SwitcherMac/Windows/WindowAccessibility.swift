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
            "Could not read the window list."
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
    private typealias CreateRemote = @convention(c) (CFData) -> Unmanaged<AXUIElement>?

    // Keep the image open for the lifetime of the cached function pointers.
    private struct Symbols {
        let getWindow: GetWindow?
        let createRemote: CreateRemote?

        init() {
            let path = "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices"
            let image = dlopen(path, RTLD_LAZY | RTLD_LOCAL)
            getWindow = image.flatMap { dlsym($0, "_AXUIElementGetWindow") }.map {
                unsafeBitCast($0, to: GetWindow.self)
            }
            createRemote = image.flatMap { dlsym($0, "_AXUIElementCreateWithRemoteToken") }.map {
                unsafeBitCast($0, to: CreateRemote.self)
            }
        }
    }

    private static let symbols = Symbols()
    static var canResolveRemoteWindows: Bool { symbols.createRemote != nil }

    static func remoteWindow(pid: pid_t, elementID: UInt64) -> AXUIElement? {
        guard let createRemote = symbols.createRemote else { return nil }

        // HIServices expects a PID, a zero word, the Cocoa tag, and a local AX element ID.
        var token = Data()
        for field in [UInt32(bitPattern: pid), 0, 0x636F636F] {
            withUnsafeBytes(of: field.littleEndian) { token.append(contentsOf: $0) }
        }
        withUnsafeBytes(of: elementID.littleEndian) { token.append(contentsOf: $0) }
        return createRemote(token as CFData)?.takeRetainedValue()
    }

    static func requireWindowIdentity() throws {
        guard symbols.getWindow != nil else { throw WindowAdapterError.windowIdentityUnsupported }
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
        guard let getWindow = symbols.getWindow else { throw WindowAdapterError.windowIdentityUnsupported }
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

    static func windows(of app: AXUIElement, includeMainAndFocused: Bool = false) throws -> [AXUIElement] {
        if includeMainAndFocused {
            // Some apps expose their key or main window even when AXWindows omits its Space.
            let names = [kAXWindowsAttribute, kAXMainWindowAttribute, kAXFocusedWindowAttribute]
            var values: CFArray?
            let status = AXUIElementCopyMultipleAttributeValues(app, names as CFArray, [], &values)
            if status == .success, let values = values as? [CFTypeRef], values.count == names.count {
                try checkConnectionErrors(in: values)
                var windows = values[0] as? [AXUIElement] ?? []
                for value in values.dropFirst() where CFGetTypeID(value) == AXUIElementGetTypeID() {
                    windows.append(value as! AXUIElement)
                }
                return windows
            }
            try checkConnection(status)
        }

        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        if result == .noValue || result == .attributeUnsupported { return [] }
        guard result == .success else { throw WindowAdapterError.accessibilityRequestFailed(result) }
        guard let windows = value as? [AXUIElement] else {
            throw WindowAdapterError.accessibilityRequestFailed(.failure)
        }
        return windows
    }

    static func standardWindowDetails(_ window: AXUIElement) throws -> (title: String, minimized: Bool)? {
        let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXMinimizedAttribute, kAXTitleAttribute]
        var rawValues: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(window, attributes as CFArray, [], &rawValues)
        guard result == .success else { throw WindowAdapterError.accessibilityRequestFailed(result) }
        guard let values = rawValues as? [Any], values.count == attributes.count else {
            throw WindowAdapterError.accessibilityRequestFailed(.failure)
        }
        try checkConnectionErrors(in: values)
        guard values[0] as? String == kAXWindowRole else { return nil }
        let subrole = values[1] as? String
        let minimized = values[2] as? Bool == true
        if subrole != kAXStandardWindowSubrole {
            // TextEdit reports minimized document windows as dialogs.
            guard minimized, subrole == kAXDialogSubrole,
                  let button = try attribute(kAXMinimizeButtonAttribute, of: window),
                  CFGetTypeID(button) == AXUIElementGetTypeID()
            else { return nil }
        }

        return (values[3] as? String ?? "", minimized)
    }

    static func focusedWindow(of app: AXUIElement) throws -> AXUIElement? {
        guard let value = try attribute(kAXFocusedWindowAttribute, of: app),
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }

        let window = value as! AXUIElement
        setTimeout(window)
        return window
    }

    private static func checkConnectionErrors(in values: [Any]) throws {
        for value in values {
            let rawValue = value as CFTypeRef
            guard CFGetTypeID(rawValue) == AXValueGetTypeID() else { continue }
            var error = AXError.success
            if AXValueGetValue(rawValue as! AXValue, .axError, &error) {
                try checkConnection(error)
            }
        }
    }

    private static func checkConnection(_ result: AXError) throws {
        if result == .cannotComplete || result == .apiDisabled {
            throw WindowAdapterError.accessibilityRequestFailed(result)
        }
    }
}
