import AppKit
import ApplicationServices
import SwitcherCore

@MainActor
public final class MacFocusObserver: FocusObserver {
    private var onFocus: (@MainActor (WindowID) -> Void)?
    private var workspaceObservers: [any NSObjectProtocol] = []
    private var registrations: [pid_t: Registration] = [:]
    private var registrationTasks: [pid_t: Task<Void, Never>] = [:]
    private var focusReads: AsyncStream<FocusRead>.Continuation?
    private var focusTask: Task<Void, Never>?
    private var lastFocus: WindowID?

    public init() {}

    isolated deinit {
        stop()
    }

    // Refresh the catalog periodically to pick up window creation and destruction.
    public func start(onFocus: @escaping @MainActor (WindowID) -> Void) throws {
        try WindowAccessibility.requireWindowIdentity()
        try WindowAccessibility.requirePermission()
        stop()
        self.onFocus = onFocus
        let (reads, continuation) = AsyncStream.makeStream(of: FocusRead.self)
        focusReads = continuation
        focusTask = Task { [weak self] in
            for await read in reads {
                guard !Task.isCancelled else { return }
                let id = try? await WindowAccessibility.run { try read.resolve() }
                guard !Task.isCancelled, let self else { return }
                guard let id, id != self.lastFocus else { continue }
                self.lastFocus = id
                self.onFocus?(id)
            }
        }

        let workspace = NSWorkspace.shared
        observe(workspace, NSWorkspace.didLaunchApplicationNotification) { observer, app in
            observer.attach(to: app)
        }
        observe(workspace, NSWorkspace.didTerminateApplicationNotification) { observer, app in
            observer.detach(pid: app.processIdentifier)
        }
        observe(workspace, NSWorkspace.didActivateApplicationNotification) { observer, app in
            observer.attach(to: app)
            observer.readFocus(of: app)
        }

        for app in workspace.runningApplications {
            attach(to: app)
        }
        if let app = workspace.frontmostApplication {
            readFocus(of: app)
        }
    }

    public func stop() {
        onFocus = nil
        focusTask?.cancel()
        focusTask = nil
        focusReads?.finish()
        focusReads = nil
        lastFocus = nil
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        for task in registrationTasks.values {
            task.cancel()
        }
        registrationTasks.removeAll()
        for registration in registrations.values {
            CFRunLoopSourceInvalidate(AXObserverGetRunLoopSource(registration.observer))
        }
        registrations.removeAll()
    }

    private func observe(
        _ workspace: NSWorkspace,
        _ name: Notification.Name,
        handler: @escaping @MainActor (MacFocusObserver, NSRunningApplication) -> Void
    ) {
        let token = workspace.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            MainActor.assumeIsolated {
                guard let self, self.onFocus != nil else { return }
                handler(self, app)
            }
        }
        workspaceObservers.append(token)
    }

    private func attach(to app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard app.isEligibleForWindowSwitching,
              registrations[pid] == nil, registrationTasks[pid] == nil
        else { return }

        let context = Context(owner: self, pid: pid)
        registrationTasks[pid] = Task { [weak self] in
            let registration = try? await WindowAccessibility.run {
                Self.register(context: context, pid: pid)
            }
            guard !Task.isCancelled, let self else { return }
            self.registrationTasks.removeValue(forKey: pid)
            guard let registration else { return }

            self.registrations[pid] = registration
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(registration.observer), .commonModes)
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                self.readFocus(of: app)
            }
        }
    }

    private func detach(pid: pid_t) {
        registrationTasks.removeValue(forKey: pid)?.cancel()
        if let registration = registrations.removeValue(forKey: pid) {
            CFRunLoopSourceInvalidate(AXObserverGetRunLoopSource(registration.observer))
        }
    }

    private func readFocus(of app: NSRunningApplication) {
        guard app.isEligibleForWindowSwitching else { return }
        focusReads?.yield(FocusRead(pid: app.processIdentifier, window: nil))
    }

    // The callback retains the window element for read-only use on the AX worker.
    private struct FocusRead: @unchecked Sendable {
        let pid: pid_t
        let window: AXUIElement?

        func resolve() throws -> WindowID? {
            // Some apps send their application element. In that case AX can only
            // tell us which window is focused at the time of the read.
            let element = try window ?? WindowAccessibility.focusedWindow(
                of: WindowAccessibility.application(pid: pid)
            )
            guard let element, let number = try WindowAccessibility.windowNumber(element) else {
                return nil
            }
            return WindowAccessibility.id(pid: pid, number: number)
        }
    }

    @MainActor
    private final class Context {
        weak var owner: MacFocusObserver?
        let pid: pid_t

        init(owner: MacFocusObserver, pid: pid_t) {
            self.owner = owner
            self.pid = pid
        }
    }

    // Registration runs off the main actor. Only the main run loop uses the observer once installed.
    private struct Registration: @unchecked Sendable {
        let observer: AXObserver
        let app: AXUIElement
        let context: Context
    }

    nonisolated private static func register(context: Context, pid: pid_t) -> Registration? {
        var observer: AXObserver?
        let created = AXObserverCreate(pid, { _, element, _, pointer in
            guard let pointer else { return }
            let context = Unmanaged<Context>.fromOpaque(pointer).takeUnretainedValue()
            let event = FocusRead(pid: context.pid, window: element)
            MainActor.assumeIsolated {
                guard let owner = context.owner,
                      let registration = owner.registrations[context.pid],
                      registration.context === context,
                      let app = NSWorkspace.shared.frontmostApplication,
                      app.processIdentifier == context.pid, app.isEligibleForWindowSwitching
                else { return }
                if let window = event.window, CFEqual(window, registration.app) {
                    owner.readFocus(of: app)
                } else {
                    owner.focusReads?.yield(event)
                }
            }
        }, &observer)
        guard created == .success, let observer else { return nil }

        let app = WindowAccessibility.application(pid: pid)
        let notification = kAXFocusedWindowChangedNotification as CFString
        let pointer = Unmanaged.passUnretained(context).toOpaque()
        guard AXObserverAddNotification(observer, app, notification, pointer) == .success else {
            return nil
        }
        return Registration(observer: observer, app: app, context: context)
    }
}
