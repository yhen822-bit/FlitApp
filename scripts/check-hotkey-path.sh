#!/bin/bash
# Drives a Flit bundle through its window commands by the hotkeys as the keyboard sends them,
# and by the launcher for comparison, over windows of the fixture and, with --chrome, over a
# TextEdit and a Chrome of the run, and writes down where each window stood before and after
# each command and what the session said (scripts/HotkeyPathHarness.swift: the configurations
# and what each one looks at are listed at its top). Run it on an unlocked desktop that nobody
# is using: it brings the windows to the front and posts hotkeys that exist only in the
# session's own preferences, each only after verifying the process, the window in front and
# that nobody else is typing. Nothing is installed or saved for the user: Flit runs as an
# isolated --inspect-ui session with its own preferences under an empty folder as its home.
# scripts/check-scope.sh checks that no file of the harnesses posts an event outside Halt.
#
# Before anything is launched the bundle is read: its executable, its architecture, the hash
# of its signature and, where the receipt of an official build is beside it, the commit it was
# built from, which has to be HEAD. A bundle older than Sources/Flit is refused.
#   scripts/check-hotkey-path.sh [Flit.app] [--only config,config] [--chrome <Google Chrome.app>]
# The exit status is 0 when every step was as expected, 1 when one was not, 2 when the run
# stopped. Results, the session's own output and summary.json are left in build/hotkey/run.
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:-build/Flit.app}
shift || true
# A bundle of the fixture: windows that count what is set on their frame, and can be told to
# keep their place, to keep a width, to keep their frame on a grid, or to take a change late.
mkdir -p build/hotkey/FlitTileFixture.app/Contents/MacOS
swiftc -parse-as-library -O scripts/TileFixture.swift -o build/hotkey/FlitTileFixture.app/Contents/MacOS/FlitTileFixture
cat > build/hotkey/FlitTileFixture.app/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.yhen.flit.tilefixture</string>
<key>CFBundleName</key><string>Flit Tile Fixture</string>
<key>CFBundleExecutable</key><string>FlitTileFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
codesign -s - -f build/hotkey/FlitTileFixture.app 2>/dev/null
# An official build leaves a receipt beside its bundle; it is held to it here, before the run.
# A bundle without one, as a local build, is not held to a commit: the array stays empty, and
# is written below in the one form the system's bash 3.2 takes for an empty array under -u.
receipt=()
if [[ -f "$app.signing" ]]; then
  source scripts/signing.sh
  verify_release_build "$app" "$app.signing"
  receipt=(--receipt "$app.signing")
fi
swiftc -parse-as-library -O scripts/HotkeyPathHarness.swift scripts/RunScope.swift \
  Sources/Flit/Features/WindowManagement/Geometry.swift \
  Sources/Flit/Features/WindowManagement/WindowWidths.swift -o build/hotkey/HotkeyPathHarness
build/hotkey/HotkeyPathHarness --app "$app" --fixture build/hotkey/FlitTileFixture.app \
  --out build/hotkey/run ${receipt[@]+"${receipt[@]}"} "$@"
