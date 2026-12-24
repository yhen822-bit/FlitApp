#!/bin/bash
# Checks what a run of the layout harness may address and may send, without launching anything.
# It compiles the harness and has it run the rules of its scope over made-up numbers and its
# own process: a process is the run's by its number and by when it started, a window by the
# number the run saw, and Return is let at a layout only where every place names a window of the
# run; a scope with no process lets no Return that could place anything. The sending of events
# is counted and not done: an event goes until a check fails, and none after, a key or a button
# let go excepted. A bundle older than the sources is refused over a bundle made for the checks.
# No file of the harnesses posts an event outside the one place that can refuse it. Nothing is
# shown, no window is read, and no session is started, so it runs on a desktop in use.
#   scripts/check-scope.sh
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/layout/scope
harness=(scripts/LayoutHarness.swift scripts/SnapPresetHarness.swift scripts/RealWindows.swift scripts/StandIns.swift
  scripts/StandInHarness.swift scripts/TilingHarness.swift scripts/HotkeyPathHarness.swift)
# (grep answers 1 when it finds nothing in any file, which is what is wanted.)
posts=$(grep -c 'post(tap:' "${harness[@]}" | awk -F: '{ total += $2 } END { print total + 0 }' || true)
if [[ $posts != 0 ]]; then
  echo "FAIL scope: $posts events are posted outside Halt.send"
  exit 1
fi
echo "PASS scope: no event is posted outside the one place that can refuse it"
swiftc -parse-as-library -O scripts/LayoutHarness.swift scripts/SnapPresetHarness.swift scripts/RealWindows.swift \
  scripts/StandIns.swift scripts/StandInHarness.swift scripts/RunScope.swift \
  Sources/Flit/Features/WindowManagement/Geometry.swift \
  Sources/Flit/Features/WindowManagement/WindowWidths.swift -o build/layout/scope/ScopeCheck
build/layout/scope/ScopeCheck --check-scope
