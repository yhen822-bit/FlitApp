#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
swift test
# --local checks a developer build (scripts/build-app.sh --local) instead of the release build.
app=build/Flit.app
if [[ ${1:-} == --local ]]; then
  app=build/local/Flit.app
  if [[ $# -gt 1 ]]; then scripts/build-app.sh --local "$2"; else scripts/build-app.sh --local; fi
else
  scripts/build-app.sh
fi
test "$(plutil -extract LSUIElement raw "$app/Contents/Info.plist")" = true
if strings "$app/Contents/MacOS/Flit" | grep -F "$HOME/" >/dev/null; then
    echo "Found absolute home path in binary" >&2
    exit 1
fi
"$app/Contents/MacOS/Flit" --smoke-test
