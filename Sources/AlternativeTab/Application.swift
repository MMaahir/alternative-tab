import AppKit
import SwitcherCore
import SwitcherMac
import SwitcherUI

@main
@MainActor
struct AlternativeTab {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate(
            keyboard: MacKeyboardEventSource(),
            catalog: MacWindowCatalog(),
            focusObserver: MacFocusObserver(),
            activator: MacWindowActivator(),
            permissionChecker: MacPermissionChecker(),
            panel: SwitcherPanel()
        )
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

