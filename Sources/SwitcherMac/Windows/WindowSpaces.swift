import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import SwitcherCore

struct WindowSpaces: Sendable {
    private typealias Connection = @convention(c) () -> Int32
    private typealias Displays = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias Membership = @convention(c) (Int32, Int, CFArray) -> Unmanaged<CFArray>?
    private typealias ProcessForPID = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias FrontProcess = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError

    private struct Symbols {
        let connection: Connection
        let displays: Displays
        let membership: Membership
        let frontProcess: FrontProcess
        let processForPID: ProcessForPID
    }

    private static let symbols: Symbols? = {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        guard let image = dlopen(path, RTLD_LAZY | RTLD_LOCAL) else { return nil }
        guard let connection = dlsym(image, "SLSMainConnectionID"),
              let displays = dlsym(image, "SLSCopyManagedDisplaySpaces"),
              let membership = dlsym(image, "SLSCopySpacesForWindows"),
              let frontProcess = dlsym(image, "_SLPSSetFrontProcessWithOptions"),
              let processForPID = dlsym(dlopen(nil, RTLD_LAZY), "GetProcessForPID")
        else {
            dlclose(image)
            return nil
        }

        // Keep the image open for the lifetime of these function pointers.
        return Symbols(
            connection: unsafeBitCast(connection, to: Connection.self),
            displays: unsafeBitCast(displays, to: Displays.self),
            membership: unsafeBitCast(membership, to: Membership.self),
            frontProcess: unsafeBitCast(frontProcess, to: FrontProcess.self),
            processForPID: unsafeBitCast(processForPID, to: ProcessForPID.self)
        )
    }()

    private let activeIDs: Set<UInt64>
    private let orderedSpaces: [(id: UInt64, label: WindowInfo.OtherSpace)]

    init?() {
        guard WindowAccessibility.canResolveRemoteWindows, let symbols = Self.symbols,
              let displays = symbols.displays(symbols.connection())?.takeRetainedValue() as? [[String: Any]],
              !displays.isEmpty
        else { return nil }

        var activeIDs: Set<UInt64> = []
        var orderedSpaces: [(UInt64, WindowInfo.OtherSpace)] = []
        var desktopNumber = 0
        for display in displays {
            guard let current = display["Current Space"] as? [String: Any],
                  let currentID = current["id64"] as? UInt64,
                  let spaces = display["Spaces"] as? [[String: Any]]
            else { return nil }
            activeIDs.insert(currentID)
            for space in spaces {
                guard let id = space["id64"] as? UInt64, let type = space["type"] as? Int else { continue }
                switch type {
                case 0:
                    desktopNumber += 1
                    orderedSpaces.append((id, .desktop(desktopNumber)))
                case 4:
                    orderedSpaces.append((id, .fullScreen))
                default:
                    continue
                }
            }
        }
        self.activeIDs = activeIDs
        self.orderedSpaces = orderedSpaces
    }

    func otherSpace(for number: CGWindowID) -> WindowInfo.OtherSpace? {
        guard let symbols = Self.symbols else { return nil }

        // Mask 7 includes both active and inactive Spaces.
        let windows = [NSNumber(value: number)] as CFArray
        guard let ids = symbols.membership(symbols.connection(), 7, windows)?.takeRetainedValue() as? [UInt64],
              activeIDs.isDisjoint(with: ids)
        else { return nil }
        return orderedSpaces.first { ids.contains($0.id) }?.label
    }

    struct Cache: Sendable {
        private struct Membership: Sendable {
            let otherSpace: WindowInfo.OtherSpace?
        }

        // Refresh occasionally for changes that do not activate a Space.
        let expiresAt = ContinuousClock.now + .seconds(30)
        private let spaces = WindowSpaces()
        private var memberships: [CGWindowID: Membership] = [:]

        var includesAllSpaces: Bool { spaces != nil }

        mutating func otherSpaces(for numbers: Set<CGWindowID>) -> [CGWindowID: WindowInfo.OtherSpace] {
            guard let spaces else { return [:] }
            memberships = memberships.filter { numbers.contains($0.key) }
            for number in numbers where memberships[number] == nil {
                memberships[number] = Membership(otherSpace: spaces.otherSpace(for: number))
            }
            return memberships.compactMapValues(\.otherSpace)
        }
    }

    static func frontWindow(_ number: CGWindowID, pid: pid_t) -> Bool {
        guard let symbols else { return false }
        var process = ProcessSerialNumber()
        guard symbols.processForPID(pid, &process) == noErr else { return false }

        // 0x200 marks the switch as user initiated.
        return symbols.frontProcess(&process, number, 0x200) == .success
    }
}
