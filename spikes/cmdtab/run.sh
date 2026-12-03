#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")"

app="$PWD/CmdTab Spike.app"
binary="$app/Contents/MacOS/CmdTabSpike"

# Keep the existing signature and executable when the inputs have not changed.
if [[ ! -x "$binary" || Spike.swift -nt "$binary" || Info.plist -nt "$binary" ]]; then
    staging="$(mktemp -d "$PWD/.build.XXXXXX")"
    trap 'rm -rf -- "$staging"' EXIT
    staged_app="$staging/CmdTab Spike.app"
    mkdir -p "$staged_app/Contents/MacOS" "$staging/cache"
    cp Info.plist "$staged_app/Contents/"
    swiftc -module-cache-path "$staging/cache" -warnings-as-errors -O Spike.swift \
        -o "$staged_app/Contents/MacOS/CmdTabSpike"
    codesign --force --sign - "$staged_app"
    codesign --verify --strict "$staged_app"
    rm -rf -- "$app"
    mv -- "$staged_app" "$app"
    rm -rf -- "$staging"
    trap - EXIT
fi

case "${1:-}" in
    --build) exit 0 ;;
    --launch-app)
        shift
        tty_path="$(tty)"
        exec open -g -n --stdout "$tty_path" --stderr "$tty_path" "$app" --args "$@"
        ;;
    *) exec "$binary" "$@" ;;
esac
