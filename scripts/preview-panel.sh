#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
swift build --scratch-path .build/ui --product PanelPreview
bin_dir="$(swift build --scratch-path .build/ui --show-bin-path)"
exec "$bin_dir/PanelPreview" "$@"
