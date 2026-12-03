import AppKit
import ServiceManagement

/// Reads and changes the login item through SMAppService.
/// The system owns the state, so the app keeps no copy of it.
@MainActor
enum LaunchAtLogin {
    /// The checkmark state that matches the current system status.
    static var menuState: NSControl.StateValue {
        switch SMAppService.mainApp.status {
        case .enabled:
            .on
        case .requiresApproval:
            .mixed
        default:
            .off
        }
    }

    /// Registers the app if it is off. Unregisters it if it is on or waiting for approval.
    static func toggle() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled, .requiresApproval:
                try service.unregister()
            default:
                try service.register()
                if service.status == .requiresApproval {
                    showApprovalAlert()
                }
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could not change Launch at login"
            alert.informativeText = error.localizedDescription
            NSApplication.shared.activate()
            alert.runModal()
        }
    }

    private static func showApprovalAlert() {
        let alert = NSAlert()
        alert.messageText = "Approve Alternative Tab in Login Items"
        alert.informativeText = "macOS needs your approval before Alternative Tab can open at login. "
            + "Turn it on in System Settings > General > Login Items."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        NSApplication.shared.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}
