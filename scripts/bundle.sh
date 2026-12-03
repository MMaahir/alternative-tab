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
mkdir -p "$app/Contents/MacOS"
install -m 755 "$bin_dir/AlternativeTab" "$app/Contents/MacOS/AlternativeTab"
install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
printf '%s\n' "$app"
