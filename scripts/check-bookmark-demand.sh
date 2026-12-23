#!/bin/bash
# Drives a signed Flit through its real interface, as an isolated --inspect-ui session over a
# fictional Chrome profile, and checks that bookmarks are read only when the user asks for
# them: nothing at launch and for an ordinary query, everything for the command of the
# launcher, and a refusal that is neither retried nor final. Run it on an unlocked desktop
# that nobody is using: it posts keys, each only after verifying that the keyboard focus is
# the search field of Flit's own panel. Nothing is installed or saved for the user.
#   scripts/check-bookmark-demand.sh [Flit.app] [--tracer dylib] [--older Flit.app]
# With --older, the earlier version is launched first on the same preferences and reads the
# profile at its launch, as every version read before. With a tracer, a library built
# outside this repository that interposes the file system calls and records the calls below
# FLIT_ACCESS_TRACE_DIR in FLIT_ACCESS_TRACE, "nothing was read" is a count; without one the
# interface is checked the same way and every count is reported as not measured.
# build/Flit.app is used when no application is given. Pictures of the windows are left in
# build/bookmark-demand/run.
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:-build/Flit.app}
shift || true
mkdir -p build/bookmark-demand
swiftc -parse-as-library -O scripts/BookmarkHarness.swift -o build/bookmark-demand/BookmarkHarness
build/bookmark-demand/BookmarkHarness --app "$app" --out build/bookmark-demand/run "$@"
