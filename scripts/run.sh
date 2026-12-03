#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
scripts/bundle.sh "$@"
app="$PWD/build/Alternative Tab.app"
bundle_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist")"

swift - "$bundle_id" "$app" <<'SWIFT'
import AppKit

let bundleURL = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
let bundlePath = bundleURL.standardizedFileURL.resolvingSymlinksInPath().path
let copies = NSRunningApplication.runningApplications(withBundleIdentifier: CommandLine.arguments[1]).filter {
    $0.bundleURL?.standardizedFileURL.resolvingSymlinksInPath().path == bundlePath
}
for copy in copies where !copy.isTerminated {
    _ = copy.terminate()
}

let deadline = ContinuousClock.now + .seconds(10)
while copies.contains(where: { !$0.isTerminated }) {
    guard ContinuousClock.now < deadline else {
        FileHandle.standardError.write(Data("Alternative Tab did not quit.\n".utf8))
        exit(1)
    }
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
}
SWIFT

exec open "$app"
