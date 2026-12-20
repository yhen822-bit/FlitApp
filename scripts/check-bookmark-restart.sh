#!/bin/bash
# Two independent test hosts share only a random defaults suite and a synthetic directory.
set -euo pipefail
cd "$(dirname "$0")/.."
export FLIT_RESTART_ID="$(uuidgen)"
unset FLIT_BOOKMARK_PANEL_MANUAL
for phase in seed restore; do
  FLIT_RESTART_PHASE="$phase" swift test --disable-automatic-resolution -j 3 --no-parallel \
    --filter bookmarkProcessRestart
done
