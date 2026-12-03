#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
app="$PWD/build/Alternative Tab.app"
mkdir -p build
demo_id="$(uuidgen | cut -c1-8)"
scratch="$(mktemp -d "$PWD/build/.demo.XXXXXX")"
keys="$scratch/demo-keys"
restore_paths="$scratch/restore-paths"
front_document="Demo C ($demo_id)"
documents_started=false
app_started=false
keys_started=false
recording_pid=""

textedit() {
    osascript - "$1" "$demo_id" <<'APPLESCRIPT'
on run argv
    set operation to item 1 of argv
    set suffix to " (" & item 2 of argv & ")"
    if operation is "close" and application "TextEdit" is not running then return
    tell application "TextEdit"
        if operation is "create" then
            repeat with letter in {"A", "B", "C"}
                set demoText to "Demo " & letter
                make new document with properties {name:demoText & suffix, text:demoText}
            end repeat
            repeat with letter in {"A", "B", "C"}
                set demoName to "Demo " & letter & suffix
                set index of window demoName to 1
            end repeat
            return
        else if operation is "focus" then
            set demoName to "Demo C" & suffix
            set index of window demoName to 1
            activate
            repeat 20 times
                if frontmost and name of front window is demoName then return
                delay 0.1
            end repeat
            error "Could not focus the demo document."
        else
            repeat with letter in {"A", "B", "C"}
                set demoName to "Demo " & letter & suffix
                if exists window demoName then close window demoName saving no
            end repeat
        end if
    end tell
end run
APPLESCRIPT
}

cleanup() {
    local status=$? path
    trap - EXIT
    trap '' HUP INT TERM
    if "$keys_started"; then "$keys" release || status=1; fi
    if [[ -n "$recording_pid" ]]; then
        kill -TERM "$recording_pid" 2>/dev/null || true
        wait "$recording_pid" 2>/dev/null || true
    fi
    if "$documents_started"; then textedit close || status=1; fi
    if "$app_started"; then "$keys" quit "$app" || status=1; fi
    if [[ -f "$restore_paths" ]]; then
        while IFS= read -r -d '' path; do
            open -n "$path" || status=1
        done < "$restore_paths"
    fi
    rm -rf "$scratch"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

swiftc scripts/demo-keys.swift -o "$keys"
"$keys" preflight
if ! codesign -dvv "$app" 2>&1 | grep '^Authority=' >/dev/null; then
    scripts/bundle.sh
fi
if ! codesign -dvv "$app" 2>&1 | grep '^Authority=' >/dev/null; then
    printf '%s\n' 'Set up a signing identity with scripts/setup-signing.sh, then rerun scripts/demo.sh.' >&2
    exit 1
fi
"$keys" quit-copies "$app" "$restore_paths"

documents_started=true
if ! textedit create; then
    printf '%s\n' 'If macOS denied Automation, open System Settings > Privacy & Security > Automation and allow the app running this script to control TextEdit.' >&2
    exit 1
fi
printf '%s\n' 'Opened three demo documents in TextEdit.'
textedit focus
app_started=true
open -g -n "$app"
"$keys" ready "$app"

mkdir -p demos
timestamp="$(date +%Y%m%d-%H%M%S)-$demo_id"
video="$PWD/demos/$timestamp.mov"
screenshot="$PWD/demos/$timestamp-panel.png"
screencapture -v -V 12 -D 1 "$video" &
recording_pid=$!
sleep 2
kill -0 "$recording_pid"

textedit focus
keys_started=true
"$keys" quick "$front_document"
sleep 1
textedit focus
"$keys" cycle "$front_document"
sleep 1
"$keys" panel-visible "$app"
screencapture -x -m "$screenshot"
"$keys" commit
sleep 1
textedit focus
"$keys" cancel "$front_document"
keys_started=false

wait "$recording_pid"
recording_pid=""
[[ -s "$video" && -s "$screenshot" ]]
textedit close
documents_started=false
"$keys" quit "$app"
app_started=false
printf '%s\n' "$video" "$screenshot"
