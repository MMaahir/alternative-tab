import AppKit

@MainActor
final class AppIconCache {
    private let fallback = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
    private var images: [pid_t: NSImage] = [:]
    private var observation: NSKeyValueObservation?

    init() {
        let workspace = NSWorkspace.shared
        refresh(from: workspace.runningApplications)
        observation = workspace.observe(\.runningApplications) { [weak self] _, _ in
            Task { @MainActor in
                // KVO can report just the changed apps. Refresh from the full list.
                self?.refresh(from: NSWorkspace.shared.runningApplications)
            }
        }
    }

    func icon(for pid: pid_t) -> NSImage? {
        images[pid] ?? fallback
    }

    private func refresh(from applications: [NSRunningApplication]) {
        let apps = applications.filter {
            $0.processIdentifier > 0 && $0.activationPolicy != .prohibited
        }
        let runningPIDs = Set(apps.map(\.processIdentifier))
        images = images.filter { runningPIDs.contains($0.key) }

        // Resolve and prepare the icon before show() reads the cache.
        for app in apps where images[app.processIdentifier] == nil {
            let size = NSSize(width: 96, height: 96)
            var rect = NSRect(origin: .zero, size: size)
            if let icon = app.icon?.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                images[app.processIdentifier] = NSImage(cgImage: icon, size: size)
            }
        }
    }
}
