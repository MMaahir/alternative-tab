import Darwin
import Foundation
import SwitcherCore
import SwitcherMac

@main
@MainActor
struct WindowProbe {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        switch arguments {
        case ["list"]:
            run {
                for window in try await MacWindowCatalog().currentSpaceWindows() {
                    printWindow(window)
                }
            }
        case ["watch"]:
            let observer = MacFocusObserver()
            do {
                try observer.start { id in
                    write("focus\t\(id.rawValue)", to: .standardOutput)
                }
            } catch {
                fail(error)
            }
            withExtendedLifetime(observer) {
                CFRunLoopRun()
            }
        case _ where arguments.count == 2 && arguments[0] == "activate":
            let id = arguments[1]
            run {
                let catalog = MacWindowCatalog()
                let windows = try await catalog.currentSpaceWindows()
                guard let window = windows.first(where: { $0.id.rawValue == id }) else {
                    throw ProbeError.windowNotFound(id)
                }
                try await MacWindowActivator(catalog: catalog).activate(window)
                write("activated\t\(id)", to: .standardOutput)
            }
        default:
            write("Usage: window-probe list | watch | activate <id>", to: .standardError)
            exit(2)
        }
    }

    private static func run(_ operation: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await operation()
                exit(0)
            } catch {
                fail(error)
            }
        }
        CFRunLoopRun()
    }

    private static func printWindow(_ window: WindowInfo) {
        let fields = [window.id.rawValue, window.appName, window.title].map { field in
            field.replacingOccurrences(of: "\t", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
        }
        write(fields.joined(separator: "\t"), to: .standardOutput)
    }

    private static func fail(_ error: any Error) -> Never {
        write("window-probe: \(error.localizedDescription)", to: .standardError)
        exit(1)
    }

    private static func write(_ line: String, to handle: FileHandle) {
        handle.write(Data((line + "\n").utf8))
    }

    private enum ProbeError: LocalizedError {
        case windowNotFound(String)

        var errorDescription: String? {
            switch self {
            case .windowNotFound(let id):
                "Window \(id) is unavailable on the current Space. Run window-probe list to get current IDs."
            }
        }
    }
}
