#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
swift test
scripts/build-app.sh
app=build/Flit.app
test "$(plutil -extract LSUIElement raw "$app/Contents/Info.plist")" = true
if strings "$app/Contents/MacOS/Flit" | grep -F "$HOME/" >/dev/null; then
    echo "Found absolute home path in binary" >&2
    exit 1
fi
"$app/Contents/MacOS/Flit" --smoke-test
