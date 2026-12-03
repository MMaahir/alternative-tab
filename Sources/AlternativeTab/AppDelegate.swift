import AppKit
import OSLog
import SwitcherCore
import SwitcherMac
import SwitcherUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private enum Status {
        case needsAccess
        case starting
        case active
        case restartRequired
        case shortcutUnavailable
        case shortcutStopped
        case focusUnavailable(String)
    }

    private static let optionShortcutKey = "useOptionTab"
    private static let requestedScreenCaptureKey = "requestedScreenRecording"

    private let keyboard: MacKeyboardEventSource
    private let catalog: any WindowCatalog
    private let focusObserver: any FocusObserver
    private let permissionChecker: MacPermissionChecker
    private let previews: WindowPreviews
    private let interaction: SwitcherInteraction
    private let logger = Logger(subsystem: "AlternativeTab", category: "Application")

    private var status: Status = .needsAccess
    private var statusItem: NSStatusItem?
    private var launchAtLoginItem: NSMenuItem?
    private var useOptionTab = UserDefaults.standard.bool(forKey: optionShortcutKey)
    private var accessibilityTrusted = false
    private var permissionTimer: Timer?
    private var screenCaptureCheck: Task<Void, Never>?
    private var refreshTimer: Timer?
    private var spaceObserver: (any NSObjectProtocol)?
    private var refreshTask: Task<Void, Never>?
    private var refreshRequested = false
    private var catalogError: String?

    init(
        keyboard: MacKeyboardEventSource,
        catalog: any WindowCatalog,
        focusObserver: any FocusObserver,
        activator: any WindowActivator,
        permissionChecker: MacPermissionChecker,
        panel: SwitcherPanel,
        previews: WindowPreviews
    ) {
        self.keyboard = keyboard
        self.catalog = catalog
        self.focusObserver = focusObserver
        self.permissionChecker = permissionChecker
        self.previews = previews
        interaction = SwitcherInteraction(
            panel: panel, keyboard: keyboard, activator: activator, previews: previews
        )
        super.init()
        previews.onAccessChange = { [weak self] _ in self?.updateMenu() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: "Alternative Tab")
        statusItem = item
        updateMenu()

        checkPermission()
        if !accessibilityTrusted {
            permissionChecker.promptForAccessibilityAccess()
        }
        permissionTimer = repeatOnMain(every: 2) {
            $0.checkPermission()
            $0.checkScreenCaptureAccess()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        screenCaptureCheck?.cancel()
        stopIntegrations()
    }

    private func repeatOnMain(every interval: TimeInterval, action: @escaping @MainActor (AppDelegate) -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { action(self) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func checkPermission() {
        let trusted = permissionChecker.isAccessibilityTrusted()
        guard trusted != accessibilityTrusted else { return }
        accessibilityTrusted = trusted
        if trusted {
            startWindowTracking()
        } else {
            stopIntegrations()
            status = .needsAccess
            updateMenu()
        }
    }

    /// Checks Screen Recording off the main thread while previews are on, so losing access
    /// drops cached frames before the next panel opens. The panel opening path never runs it.
    /// It only reports lost access. A stale allowed result must not undo a loss a capture reported.
    private func checkScreenCaptureAccess() {
        guard previews.isAllowed, screenCaptureCheck == nil else { return }
        let checker = permissionChecker
        screenCaptureCheck = Task { [weak self] in
            let allowed = await Task.detached { checker.isScreenCaptureAllowed() }.value
            guard let self else { return }
            self.screenCaptureCheck = nil
            if !allowed { self.previews.updateAccess(false) }
        }
    }

    private func startWindowTracking() {
        do {
            try focusObserver.start { [weak self] id in
                guard let self else { return }
                self.interaction.recordFocus(id)
                if !self.interaction.recentWindows.contains(where: { $0.id == id }) {
                    self.requestRefresh()
                }
            }
        } catch {
            if !permissionChecker.isAccessibilityTrusted() {
                checkPermission()
                return
            }
            status = .focusUnavailable(error.localizedDescription)
            updateMenu()
            return
        }

        status = .starting
        updateMenu()
        let center = NSWorkspace.shared.notificationCenter
        spaceObserver = center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.spaceDidChange() }
        }
        refreshTimer = repeatOnMain(every: 1) { $0.requestRefresh() }
        requestRefresh()
    }

    private func stopIntegrations() {
        keyboard.setCanOpen(false)
        stopKeyboard()
        focusObserver.stop()
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
            self.spaceObserver = nil
        }
        refreshTimer?.invalidate()
        refreshTimer = nil
        refreshRequested = false
        refreshTask?.cancel()

        interaction.stop()
        catalogError = nil
    }

    private func spaceDidChange() {
        interaction.spaceDidChange()
        requestRefresh()
    }

    private func requestRefresh() {
        guard refreshTimer != nil else { return }
        guard refreshTask == nil else {
            refreshRequested = true
            return
        }

        let space = interaction.space
        refreshTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.refreshTask = nil
                if self.refreshRequested {
                    self.refreshRequested = false
                    self.requestRefresh()
                }
            }

            guard !Task.isCancelled, space == self.interaction.space else { return }
            do {
                let windows = try await self.catalog.windows()
                guard !Task.isCancelled, self.interaction.applySnapshot(windows, for: space) else { return }
                let recovered = self.catalogError != nil
                self.catalogError = nil
                if case .starting = self.status {
                    self.startKeyboard()
                } else if recovered {
                    self.updateMenu()
                }
            } catch {
                guard !Task.isCancelled, space == self.interaction.space else { return }
                if !self.permissionChecker.isAccessibilityTrusted() {
                    self.checkPermission()
                } else if self.catalogError != error.localizedDescription {
                    self.catalogError = error.localizedDescription
                    self.updateMenu()
                }
            }
        }
    }

    private func startKeyboard() {
        let shortcut = ShortcutConfig(modifier: useOptionTab ? .option : .command)
        do {
            try keyboard.start(shortcut: shortcut, onFailure: { [weak self] in
                self?.keyboardDidStop()
            }) { [weak self] event in
                self?.interaction.handle(event)
            }
            status = .active
            requestScreenCaptureOnce()
        } catch {
            if error == .tapCreationFailed {
                if !permissionChecker.isAccessibilityTrusted() {
                    checkPermission()
                    return
                }
                status = .restartRequired
            } else {
                status = .shortcutUnavailable
            }
            logger.error("\(error.localizedDescription, privacy: .public)")
        }
        updateMenu()
    }

    private func stopKeyboard() {
        keyboard.stop()
        interaction.reset()
    }

    private func keyboardDidStop() {
        interaction.reset()
        guard permissionChecker.isAccessibilityTrusted() else {
            checkPermission()
            return
        }
        status = .shortcutStopped
        updateMenu()
    }

    /// Asks for Screen Recording the first time the shortcut works. The menu offers it afterward.
    private func requestScreenCaptureOnce() {
        let defaults = UserDefaults.standard
        guard !previews.isAllowed, !defaults.bool(forKey: Self.requestedScreenCaptureKey) else { return }
        defaults.set(true, forKey: Self.requestedScreenCaptureKey)
        permissionChecker.requestScreenCaptureAccess()
    }
}

extension AppDelegate {
    private func updateMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        let title: String
        switch status {
        case .needsAccess:
            title = "Needs Accessibility access"
        case .starting:
            title = catalogError ?? "Reading windows…"
        case .active:
            title = catalogError ?? (useOptionTab ? "Active: Option+Tab" : "Active: Cmd+Tab")
        case .restartRequired:
            title = "Restart Alternative Tab to finish setup"
        case .shortcutUnavailable:
            title = "Shortcut capture unavailable"
        case .shortcutStopped:
            title = "Shortcut capture stopped"
        case .focusUnavailable(let error):
            title = error
        }
        let statusLine = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)

        switch status {
        case .needsAccess:
            addItem("Grant Accessibility access…", action: #selector(openAccessibilitySettings), to: menu)
        case .restartRequired:
            addItem("Restart Alternative Tab", action: #selector(restart), to: menu)
        case .shortcutUnavailable, .shortcutStopped, .focusUnavailable:
            addItem("Retry", action: #selector(retry), to: menu)
        case .starting, .active:
            break
        }

        if !previews.isAllowed {
            addItem("Allow Screen Recording for previews…", action: #selector(openScreenCaptureSettings), to: menu)
        }

        menu.addItem(.separator())
        let shortcut = addItem(
            "Use Option+Tab instead of Cmd+Tab", action: #selector(toggleShortcut), to: menu
        )
        shortcut.state = useOptionTab ? .on : .off
        launchAtLoginItem = addItem("Launch at login", action: #selector(toggleLaunchAtLogin), to: menu)
        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "Quit Alternative Tab", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"
        )
        quit.target = NSApplication.shared
        menu.addItem(quit)
        statusItem?.menu = menu
    }

    @discardableResult
    private func addItem(_ title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    // The system can change the login item outside the app, so read it each time the menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        launchAtLoginItem?.state = LaunchAtLogin.menuState
    }

    @objc private func toggleLaunchAtLogin() {
        LaunchAtLogin.toggle()
    }

    @objc private func openAccessibilitySettings() {
        permissionChecker.openAccessibilitySettings()
    }

    @objc private func openScreenCaptureSettings() {
        permissionChecker.requestScreenCaptureAccess()
        permissionChecker.openScreenCaptureSettings()
    }

    @objc private func retry() {
        checkPermission()
        switch status {
        case .focusUnavailable:
            startWindowTracking()
        case .shortcutUnavailable, .shortcutStopped:
            startKeyboard()
        default:
            break
        }
    }

    @objc private func toggleShortcut() {
        useOptionTab.toggle()
        UserDefaults.standard.set(useOptionTab, forKey: Self.optionShortcutKey)
        stopKeyboard()
        checkPermission()
        switch status {
        case .active, .shortcutUnavailable, .shortcutStopped, .restartRequired:
            startKeyboard()
        default:
            updateMenu()
        }
    }

    @objc private func restart() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { [weak self] _, error in
            Task { @MainActor in
                if let error {
                    self?.logger.error("Relaunch failed. \(error.localizedDescription, privacy: .public)")
                    let alert = NSAlert(error: error)
                    alert.runModal()
                } else {
                    NSApplication.shared.terminate(nil)
                }
            }
        }
    }
}
