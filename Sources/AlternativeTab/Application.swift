import AppKit
import SwitcherCore
import SwitcherMac
import SwitcherUI

@main
@MainActor
struct AlternativeTab {
    static func main() {
        let app = NSApplication.shared
        let catalog = MacWindowCatalog()
        let permissionChecker = MacPermissionChecker()
        let delegate = AppDelegate(
            keyboard: MacKeyboardEventSource(),
            catalog: catalog,
            focusObserver: MacFocusObserver(),
            activator: MacWindowActivator(catalog: catalog),
            permissionChecker: permissionChecker,
            panel: SwitcherPanel(),
            previews: WindowPreviews(
                capture: MacWindowPreviewCapture(),
                isAllowed: permissionChecker.isScreenCaptureAllowed()
            )
        )
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
