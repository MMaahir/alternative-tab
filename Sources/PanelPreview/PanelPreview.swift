import AppKit
import SwitcherCore
import SwitcherUI

@main
@MainActor
struct PanelPreview {
    static func main() {
        let arguments = CommandLine.arguments.dropFirst()
        let count = arguments.first.flatMap(Int.init) ?? (arguments.isEmpty ? 3 : 0)
        guard arguments.count <= 1, count > 0 else {
            FileHandle.standardError.write(Data("Usage: PanelPreview [positive item count]\n".utf8))
            exit(2)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            let panel = SwitcherPanel()
            let items = sampleItems(count: count)
            panel.show(items: items, selectedIndex: 0)
            for step in 1...28 {
                try? await Task.sleep(for: .milliseconds(700))
                panel.updateSelection(index: step % items.count)
            }
            panel.hide()
            app.terminate(nil)
        }
        app.run()
    }

    private static func sampleItems(count: Int) -> [WindowInfo] {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        return (0..<count).map { index in
            let app = apps.isEmpty ? nil : apps[index % apps.count]
            let appName = app?.localizedName ?? "Sample App"
            let title: String
            switch index {
            case 0:
                title = "Quarterly planning notes and discussion for the upcoming team meeting"
            case 1:
                title = ""
            default:
                title = "\(appName) window \(index + 1)"
            }
            return WindowInfo(
                id: WindowID(rawValue: "preview-\(index)"),
                pid: app?.processIdentifier ?? 0,
                appName: appName,
                title: title,
                bundleIdentifier: app?.bundleIdentifier
            )
        }
    }
}
