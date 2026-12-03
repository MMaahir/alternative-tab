#!/usr/bin/env bash
set -euo pipefail

case "${1:-}" in
    ""|--release) configuration=release ;;
    --debug) configuration=debug ;;
    *) printf 'Usage: %s [--release|--debug]\n' "$0" >&2; exit 2 ;;
esac
if (( $# > 1 )); then
    printf 'Usage: %s [--release|--debug]\n' "$0" >&2
    exit 2
fi

cd "$(dirname "$0")/.."
swift build --configuration "$configuration" --product AlternativeTab
bin_dir="$(swift build --configuration "$configuration" --show-bin-path)"

app="$PWD/build/Alternative Tab.app"
mkdir -p "$(dirname "$app")"
staging="$(mktemp -d "$PWD/build/.alternative-tab.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
staged_app="$staging/Alternative Tab.app"
mkdir -p "$staged_app/Contents/MacOS"
install -m 755 "$bin_dir/AlternativeTab" "$staged_app/Contents/MacOS/AlternativeTab"
install -m 644 Resources/Info.plist "$staged_app/Contents/Info.plist"
if [[ -z ${SIGN_IDENTITY+x} ]]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning | awk -F '"' '
        $2 == "Alternative Tab Local Signing" && !found {
            split($1, fields, " ")
            print fields[2]
            found = 1
        }
    ')"
fi
codesign --force --sign "${SIGN_IDENTITY:--}" "$staged_app"
codesign --verify --strict "$staged_app"

swift - "$staged_app" "$app" <<'SWIFT'
import Darwin

let staged = CommandLine.arguments[1]
let destination = CommandLine.arguments[2]
if renameatx_np(AT_FDCWD, staged, AT_FDCWD, destination, UInt32(RENAME_EXCL)) != 0 {
    // Swap atomically so the existing bundle stays in place if replacement fails.
    guard errno == EEXIST,
          renameatx_np(AT_FDCWD, staged, AT_FDCWD, destination, UInt32(RENAME_SWAP)) == 0 else {
        perror("Replacing Alternative Tab.app")
        exit(1)
    }
}
SWIFT

printf '%s\n' "$app"
