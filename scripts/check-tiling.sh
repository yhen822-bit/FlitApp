#!/bin/bash
# Drives a signed Flit through its real launcher over two windows with synthetic documents and
# measures how the left and right cycles meet: for each press, the frame Flit asks for (from
# the product's own geometry), the frame the window settles at, and the signed overlap
# between the two windows. Run it on an unlocked desktop that nobody is using: it brings the
# two windows to the front and posts arrow keys and Return, each only after verifying that
# the frontmost application is the fixture and the keyboard focus is the search field of
# Flit's own panel. Nothing is installed or saved for the user; Flit runs as an isolated
# --inspect-ui session with its own preferences under an empty folder as its home. The fixture
# starts first and the session is told its process, by number and by when it started: it acts on
# the windows of that process alone. A bundle older than Sources/Flit is refused, one with a
# receipt beside it is held to it and to HEAD, a key is sent from one place only and a check
# that fails stops the sending, and the keyboard and the pointer have to have been idle.
#   scripts/check-tiling.sh [Flit.app] [--only config,config]
# Configurations: default settings in both orders and the reverse pair, then odd and
# divided available widths from a gap or an edge margin, custom steps that add to 100% and
# to more, and windows that refuse to go as narrow as the step asks. Results, pictures of
# the two windows and of their seam, and summary.json are left in build/tiling/run.
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:-build/Flit.app}
shift || true
fixture=build/tiling/FlitTileFixture.app
mkdir -p "$fixture/Contents/MacOS"
swiftc -parse-as-library -O scripts/TileFixture.swift -o "$fixture/Contents/MacOS/FlitTileFixture"
cat > "$fixture/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.yhen.flit.tilefixture</string>
<key>CFBundleName</key><string>Flit Tile Fixture</string>
<key>CFBundleExecutable</key><string>FlitTileFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
codesign -s - -f "$fixture" 2>/dev/null
# An official build leaves a receipt beside its bundle; it is held to it here, before the run.
# A bundle without one, as a local build, is not held to a commit: the array stays empty, and
# is written below in the one form the system's bash 3.2 takes for an empty array under -u.
receipt=()
if [[ -f "$app.signing" ]]; then
  source scripts/signing.sh
  verify_release_build "$app" "$app.signing"
  receipt=(--receipt "$app.signing")
fi
swiftc -parse-as-library -O scripts/TilingHarness.swift scripts/RunScope.swift \
  Sources/Flit/Features/WindowManagement/Geometry.swift \
  Sources/Flit/Features/WindowManagement/WindowWidths.swift -o build/tiling/TilingHarness
build/tiling/TilingHarness --app "$app" --fixture "$fixture" --out build/tiling/run ${receipt[@]+"${receipt[@]}"} "$@"
