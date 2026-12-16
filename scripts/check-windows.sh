#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:-build/Flit.app}
fixture=build/FlitWindowFixture.app
log=$(mktemp)
temporary=""
cleanup() {
    rm -f "$log"
    if [[ -n "$temporary" ]]; then rm -rf "$temporary"; fi
}
trap cleanup EXIT
if [[ "${3:-}" == --check-cycles || "${3:-}" == --check-min-width ]]; then
    temporary=$(mktemp -d build/cycles.XXXXXX)
    fixture="$temporary/FlitWindowFixture.app"
fi
mkdir -p "$fixture/Contents/MacOS"
swiftc -parse-as-library scripts/WindowFixture.swift -o "$fixture/Contents/MacOS/FlitWindowFixture"
cat > "$fixture/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.yhen.flit.windowfixture</string>
<key>CFBundleName</key><string>Flit Window Test</string>
<key>CFBundleExecutable</key><string>FlitWindowFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
codesign -s - -f "$fixture"
args=(--smoke-test --check-windows "$PWD/$fixture")
expected="PASS: external windows"
if [[ "${3:-}" == --check-cycles || "${3:-}" == --check-min-width ]]; then
    args+=("$3")
    expected="PASS: window cycles"
fi
if [[ "${3:-}" == --check-app ]]; then
    args+=(--check-app)
    expected="PASS: application shortcut"
fi
if [[ "${3:-}" == --check-dialogs ]]; then
    args+=(--check-dialogs)
    expected="PASS: dialog checks"
fi
if [[ "${3:-}" == --check-hotkeys || "${3:-}" == --manual-hotkeys ]]; then
    args+=("$3")
    expected="PASS: all window hotkeys"
fi
if [[ "${2:-}" == --direct ]]; then
    "$app/Contents/MacOS/Flit" "${args[@]}" > "$log"
else
    open -n -W --stdout "$log" "$app" --args "${args[@]}"
fi
cat "$log"
grep -q "^$expected" "$log"
