#!/bin/bash
# Drives a signed Flit through its real launcher and its split layout panel over windows with
# synthetic documents, and measures the panel and what it does: its size before and after its
# list arrives, its buttons, the keys it takes and where a click lands, and where the windows
# end for each share, side and choice. Run it on an unlocked desktop that nobody is using: it
# brings the documents to the front and posts keys, clicks and three hotkeys that exist only in
# the session's own preferences, each only after verifying that the frontmost application is
# the fixture, that the keyboard focus is Flit's own panel and that nobody else is typing.
# Nothing is installed or saved for the user; Flit runs as an isolated --inspect-ui session
# with its own preferences under an empty folder as its home. The session is told the processes
# the run started, each by its number and by when it started (FLIT_INSPECTION_SNAP_PIDS), and
# lists no window of any other on any page. The harness keeps its own list, of the windows of
# those processes by their numbers: before a Return or an Apply that may move a window, it reads
# that every place, or the other side, names a window of the run; any other, and it leaves the
# panel by Escape and stops. scripts/check-scope.sh checks those rules without launching anything.
#
# Before anything is launched the bundle is read (scripts/RunScope.swift): its executable, its
# architecture, the hash of its signature and, where the receipt of an official build is beside
# it, the commit it was built from, which has to be HEAD. Once a session is up, the file it was
# started from and the hash of the code it runs are read again, and have to be the bundle's.
# A key, a click or a drag is sent from one place only, and a check that fails stops the
# sending. The keyboard and the pointer have to have been idle for 30 seconds, and no other
# harness and no inspection session of Flit may run.
#
# The stand-ins for windows nobody meant to move (scripts/StandIns.swift,
# scripts/StandInHarness.swift) are windows of the fixture only: two processes of one
# application, as the pages of a run and a window someone else has open are, one of them not
# named to the session, and the
# fixture counts what is set on the frame of each window. The second application is the
# fixture built once more under another name and identifier.
#
# The third phase adds drags and layouts by name (scripts/SnapPresetHarness.swift): a window
# dragged by its bar to an edge with the setting off and on, away from the edge, with Escape,
# a resize and a drag of text; a layout saved, placed, brought back, kept over a restart,
# refused and removed. The session writes what its watcher sees to trace.log of the configuration.
#   scripts/check-layout.sh [Flit.app] [--only config,config] [--scenarios a,b] [--probe]
# A session is sent hotkeys only where a scenario needs them. They are seeded into the
# session's own suite as F20 with three sets of modifiers: of the function keys a person can
# record, F17 to F19 do not reach a Carbon hot key on some machines when another process posts
# them. Before anything is sent, the session's settings are read to show those three bindings.
# Configurations: light with two documents, six documents, dark, and minimum widths that make
# a side yield or the screen too crowded. Results, pictures of the panel and summary.json are
# left in build/layout/run.
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:-build/Flit.app}
shift || true
# A bundle of the fixture: the same executable under another name and identifier.
#   fixture_bundle <folder> <identifier> <name>
fixture_bundle() {
  local folder=$1
  mkdir -p "$folder/Contents/MacOS"
  swiftc -parse-as-library -O scripts/TileFixture.swift -o "$folder/Contents/MacOS/FlitTileFixture"
  cat > "$folder/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleName</key><string>$3</string>
<key>CFBundleExecutable</key><string>FlitTileFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
  codesign -s - -f "$folder" 2>/dev/null
}
fixture_bundle build/layout/FlitTileFixture.app org.yhen.flit.tilefixture "Flit Tile Fixture"
fixture_bundle build/layout/FlitTilePages.app org.yhen.flit.tilepages "Flit Tile Pages"
# An official build leaves a receipt beside its bundle; it is held to it here, before the run.
# A bundle without one, as a local build, is not held to a commit: the array stays empty, and
# is written below in the one form the system's bash 3.2 takes for an empty array under -u.
receipt=()
if [[ -f "$app.signing" ]]; then
  source scripts/signing.sh
  verify_release_build "$app" "$app.signing"
  receipt=(--receipt "$app.signing")
fi
swiftc -parse-as-library -O scripts/LayoutHarness.swift scripts/SnapPresetHarness.swift scripts/RealWindows.swift \
  scripts/StandIns.swift scripts/StandInHarness.swift scripts/RunScope.swift \
  Sources/Flit/Features/WindowManagement/Geometry.swift \
  Sources/Flit/Features/WindowManagement/WindowWidths.swift -o build/layout/LayoutHarness
build/layout/LayoutHarness --app "$app" --fixture build/layout/FlitTileFixture.app \
  --pages build/layout/FlitTilePages.app --out build/layout/run ${receipt[@]+"${receipt[@]}"} "$@"
