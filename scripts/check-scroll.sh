#!/bin/bash
# Exercises the scrolling screenshot of a signed Flit through its real interface against a
# synthetic Chinese article and a synthetic chat in WebKit, a native text view, a second
# Chrome with a disposable profile and, when Safari is running, one private window of Safari,
# and compares every result with the same window captured at exact scroll positions. Run it
# on an unlocked desktop that nobody is using: it moves the pointer.
#   scripts/check-scroll.sh [Flit.app] [scenario ...]
# Every click first verifies the topmost window and the accessibility element under it, and
# stops at the first sign of outside input. Nothing is installed, saved or pasted for the
# user; Flit runs as an isolated --inspect-ui session with a private pasteboard.
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:-build/Flit.app}
shift || true
fixture=build/scroll/FlitScrollFixture.app
mkdir -p "$fixture/Contents/MacOS"
swiftc -parse-as-library -O scripts/ScrollFixture.swift -o "$fixture/Contents/MacOS/FlitScrollFixture"
cat > "$fixture/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.yhen.flit.scrollfixture</string>
<key>CFBundleName</key><string>Flit Scroll Fixture</string>
<key>CFBundleExecutable</key><string>FlitScrollFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
codesign -s - -f "$fixture" 2>/dev/null
swiftc -parse-as-library -O scripts/ScrollHarness.swift -o build/scroll/ScrollHarness
chrome=""
[[ -d "/Applications/Google Chrome.app" ]] && chrome="/Applications/Google Chrome.app"
build/scroll/ScrollHarness --app "$app" --out build/scroll/run --fixture "$fixture" --chrome "$chrome" "$@"
