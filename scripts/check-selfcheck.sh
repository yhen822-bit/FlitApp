#!/bin/bash
# Runs the isolated self-checks inside a Flit bundle, or inside a release image, and holds what
# they say to what the tests hold it to. A check is `--inspect-ui --self-check <name>` in a
# session of its own: it runs before the application, its state or any window is made, makes
# its own data in a folder of its own and keeps its preferences in memory, sends nothing to the
# system, to another process or to the pasteboard, asks for no authorization and exits. Nothing
# is installed, saved or changed for the user.
#   scripts/check-selfcheck.sh [Flit.app | Flit-x.y.z-arm64.dmg]
# build/Flit.app is used when nothing is given. An image is mounted read-only and its own
# Flit.app is run where it is. The bundle must pass the release signature checks and, where the
# receipt of an official build is beside it, be the build of the current commit.
# The exit status is 0 when every check held, 1 when one did not, 2 when the run stopped, 3
# when the launcher check was skipped because somebody was at the machine. That check shows a
# panel, so it runs only on an unlocked desktop where the keyboard and the pointer have been
# idle for 30 seconds; the moment either reports, the panel closes and the check stops. No key,
# click or pasteboard event is ever sent: the launcher's own field editor is edited in the
# process. A request refused by the binary is expected to end with 2 and is checked as such.
# The checks name what they saw; the lines they must print are in here. The output of each run
# is left in build/selfcheck/run, with the timings of the launcher by mode and delay.
set -euo pipefail
cd "$(dirname "$0")/.."
given=${1:-build/Flit.app}
[[ $given == /* ]] || given=$PWD/$given
source scripts/signing.sh
out=build/selfcheck/run
mkdir -p "$out"
log=$(mktemp "$out/run.XXXXXX")
mount=""
pid=""
cleanup() {
  local status=$?
  trap - EXIT
  [[ -z $pid ]] || kill "$pid" 2>/dev/null || true
  if [[ -n $mount ]]; then
    hdiutil detach -quiet "$mount" >/dev/null 2>&1 || hdiutil detach -force -quiet "$mount" >/dev/null 2>&1 || true
    rmdir "$mount" 2>/dev/null || true
  fi
  exit "$status"
}
trap cleanup EXIT

if [[ -d $given ]]; then
  app=$given
elif [[ -f $given ]]; then
  mount=$(mktemp -d "${TMPDIR:-/tmp}/flit-selfcheck.XXXXXX")
  verify_release_image "$given"
  hdiutil attach -nobrowse -quiet -readonly -noverify -mountpoint "$mount" "$given" >/dev/null
  app="$mount/Flit.app"
else
  echo "No bundle or image at $given" >&2
  exit 2
fi
# A bundle beside its receipt, and an image, are held to the release pins; a bundle without a
# receipt, as a local build, only to an intact signature of its own.
if [[ -f $app.signing ]]; then verify_release_build "$app" "$app.signing"
elif [[ -n $mount ]]; then verify_release_app "$app"
else codesign --verify --strict "$app" 2>/dev/null || { echo "$app: broken signature" >&2; exit 2; }
fi
[[ $(lipo -archs "$app/Contents/MacOS/Flit") == arm64 ]] || { echo "Not an arm64 bundle" >&2; exit 2; }
binary=$app/Contents/MacOS/Flit
cdhash=$(signing_field "$app" 'CDHash=')
# Another check session holds the same desktop.
others=$(pgrep -f 'MacOS/Flit --(smoke-test|inspect-ui)' || true)
[[ -z $others ]] || { echo "Another Flit check session is running; nothing was started." >&2; exit 2; }

passed=0
failed=0
ok() { echo "PASS $1"; passed=$((passed + 1)); }
bad() { echo "FAIL $1" >&2; failed=$((failed + 1)); }
# field <key>: the value of `key=value` among the words of the last line that starts with $2.
field() { grep "^$2 " "$log" | tail -1 | tr ' ' '\n' | sed -n "s/^$1=//p" | head -1; }
# preferences: how many preferences domains of test sessions are in the user's Preferences, by
# name only. The checks keep their preferences in memory, so the number must not move.
preferences() {
  find "$HOME/Library/Preferences" -maxdepth 1 -name 'Flit.Test.*.plist' 2>/dev/null | wc -l | tr -d ' '
}
before=$(preferences)
# run <session> <arguments...>: the binary in that session, or in none when the name is empty,
# until it ends. Its exit status is returned; 2 when it had not ended after four minutes.
run() {
  local session=$1 waited=0 status=0
  shift
  : >"$log"
  FLIT_INSPECTION_ID="$session" "$binary" "$@" >"$log" 2>&1 &
  pid=$!
  while kill -0 "$pid" 2>/dev/null && [[ $waited -lt 240 ]]; do sleep 1; waited=$((waited + 1)); done
  if kill -0 "$pid" 2>/dev/null; then kill "$pid"; wait "$pid" 2>/dev/null || true; return 2; fi
  wait "$pid" || status=$?
  return "$status"
}
# header <name>: the process said what the script started and what it verified.
header() {
  local status=0
  [[ $(field pid self) == "$pid" ]] || { bad "$1: the process is not the one started"; status=1; }
  [[ $(echo "$cdhash" | tr a-z A-Z) == "$(field cdhash self | tr a-z A-Z)" ]] || { bad "$1: the running code is not the verified signature"; status=1; }
  [[ $(field arch self) == arm64 ]] || { bad "$1: not arm64"; status=1; }
  return "$status"
}

echo "== refused: asked for in any other way"
for arguments in \
  "--self-check bookmarks" \
  "--inspect-ui --self-check bookmarks" \
  "--inspect-ui --self-check smoke" \
  "--inspect-ui --self-check" \
  "--inspect-ui --self-check bookmarks extra" \
  "--inspect-ui --self-check bookmarks --self-check launcher"; do
  # shellcheck disable=SC2086
  status=0
  run "" $arguments || status=$?
  if [[ $status == 2 && $(sed -n 1p "$log") == "FAIL: --self-check"* && $(grep -c '^self ' "$log") == 0 ]]; then
    ok "refused, nothing run: $arguments"
  else
    bad "not refused: $arguments (exit $status)"; cat "$log"
  fi
done
status=0
run "not-a-uuid" --inspect-ui --self-check bookmarks || status=$?
if [[ $status == 2 && $(sed -n 1p "$log") == FAIL:* && $(grep -c '^self ' "$log") == 0 ]]; then
  ok "refused, nothing run: a session identifier that is no UUID"
else
  bad "not refused: a session identifier that is no UUID"; cat "$log"
fi
session=$(uuidgen)

echo "== bookmarks: a folder confirmed while a rescan of it is in flight"
status=0
run "$session" --inspect-ui --self-check bookmarks || status=$?
cp "$log" "$out/bookmarks.log"
header bookmarks || true
cat >"$out/bookmarks.expected" <<'EXPECTED'
scenario confirmed
enabled count=6 status=indexed(count: 6, profiles: 2, partial: false, truncated: false)
selected count=1 manual=true
refused count=0 issue=denied reference=saved
rescan-held readings=1 running=true count=0
authorized count=1 manual=true error=nil issue=nil reference=kept running=false
reopened count=1 manual=true issue=nil reference=kept
attempts=9
scenario cancelled
enabled count=6 status=indexed(count: 6, profiles: 2, partial: false, truncated: false)
selected count=1 manual=true
refused count=0 issue=denied reference=saved
rescan-held readings=1 running=true count=0
authorized count=0 manual=true error=nil issue=denied reference=kept running=false
released count=1 issue=nil error=nil reference=kept
attempts=9
scenario stillDenied
enabled count=6 status=indexed(count: 6, profiles: 2, partial: false, truncated: false)
selected count=1 manual=true
refused count=0 issue=denied reference=saved
rescan-held readings=1 running=true count=0
authorized count=0 manual=true error=denied issue=denied reference=kept running=false
released count=1 issue=nil error=nil reference=kept
attempts=9
folders made=3 left=0 preferences in memory
PASS bookmarks
EXPECTED
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
build=$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")
# What the model published while the superseded scan drained and the confirmed folder was reread
# depends on how the two interleave: those lines are held to their ends, the rest to the letter.
events() { grep -E '^(invalidated|published) ' "$log"; }
between() { awk -v from="$1" -v to="$2" '$0 == from { on = 1 } $0 == to { on = 0 } on && /^(invalidated|published) /' "$log"; }
if [[ $status == 0 && $(field version self) == "$version" && $(field build self) == "$build" ]] \
  && diff <(grep -v -e '^self ' -e '^invalidated ' -e '^published ' "$log") "$out/bookmarks.expected" >/dev/null \
  && [[ $(between 'scenario confirmed' 'authorized count=1' | head -1) == "invalidated count=0" ]] \
  && [[ $(between 'scenario confirmed' 'authorized count=1' | tail -1) == "published count=1 issue=nil running=true" ]] \
  && [[ $(between 'scenario confirmed' 'authorized count=1' | grep -c '^published count=1') == 1 ]] \
  && [[ -z $(between 'scenario cancelled' 'authorized count=0 manual=true error=nil' | grep '^published count=1') ]] \
  && [[ -z $(between 'scenario stillDenied' 'authorized count=0 manual=true error=denied' | grep '^published count=1') ]]; then
  ok "process $(field pid self), code $(field cdhash self), $version ($build), every line as the tests hold it"
else
  bad "bookmarks (exit $status)"
  diff <(grep -v -e '^self ' -e '^invalidated ' -e '^published ' "$log") "$out/bookmarks.expected" || true
fi

echo "== launcher: its own panel, edited through its field editor"
skipped=0
status=0
run "$session" --inspect-ui --self-check launcher || status=$?
cp "$log" "$out/launcher.log"
header launcher || true
if [[ $status == 3 ]]; then
  echo "SKIP launcher: $(sed -n 's/^SKIP launcher: //p' "$log"); not verified in this run"
  skipped=1
elif [[ $status == 0 && $(tail -1 "$log") == "PASS launcher" ]]; then
  problems=0
  for key in echoErrors resultErrors beatOver500 iconStale; do
    [[ $(field $key summary) == 0 ]] || { bad "launcher: $key is $(field $key summary)"; problems=1; }
  done
  [[ $(field icons summary) == 1 ]] || { bad "launcher: the icon round did not run"; problems=1; }
  for key in visible key editorOwns; do
    [[ $(field $key focus) == true ]] || { bad "launcher: $key is $(field $key focus)"; problems=1; }
  done
  [[ $(field windows focus) == 1 ]] || { bad "launcher: windows is $(field windows focus)"; problems=1; }
  for key in placeholder reuse match; do
    [[ $(field $key icon) == true ]] || { bad "launcher: icon $key is $(field $key icon)"; problems=1; }
  done
  # The window server had the panel on screen: an opening that stays up for a tenth of a
  # second is seen there, and the state is known to lag an opening by a few heartbeats.
  read -r onscreen uptime <<<"$(field onScreen summary | tr / ' ')"
  openings=$(field openings summary) unseen=$(field unseen summary) slowest=$(field slowest summary)
  if [[ ${unseen:-1} == 0 && ${openings:-0} -gt 0 ]]; then
    ok "the window server had the panel on screen: $openings openings seen there, none up for a tenth of a second unseen, the slowest $slowest heartbeats to be seen ($onscreen of $uptime heartbeats while it was up)"
  else
    bad "launcher: on screen in ${openings:-?} openings, ${unseen:-?} unseen, slowest ${slowest:-?} heartbeats, ${onscreen:-?} of ${uptime:-?} heartbeats"; problems=1
  fi
  # An icon asked for before is not read again: it is there before one read for the first time.
  if awk -v cached="$(field cached icon)" -v read="$(field read icon)" 'BEGIN { exit !(cached >= 0 && cached < read) }'; then
    :
  else
    bad "launcher: the cached icon took $(field cached icon) ms, the read one $(field read icon) ms"; problems=1
  fi
  if [[ $problems == 0 ]]; then
    ok "process $(field pid self): every edit echoed and every result matched; the panel was the one visible window, key, its field editor the first responder"
  fi
  echo "-- focus: $(grep '^focus ' "$log")"
  echo "-- heartbeat: $(grep '^summary ' "$log")"
  echo "-- icon: $(grep '^icon ' "$log")"
  python3 -I - "$out/launcher.log" <<'TIMINGS'
import collections, math, sys
rows = collections.defaultdict(list)
for line in open(sys.argv[1]):
    w = line.split()
    if not w: continue
    if w[0] == "open":
        rows["toggle      " + w[3] + " " + w[2]].append(float(w[4]))
        if w[3] != "only":
            rows["first edit  " + w[3] + " " + w[2]].append(float(w[5]))
        rows["finish      " + w[3] + " " + w[2]].append(float(w[6]))
    elif w[0] == "key":
        rows["edit        " + w[3]].append(float(w[6]))
        rows["draw        " + w[3]].append(float(w[7]))
print("-- timings in ms: n, p95, max (from the panel being up, unless the toggle)")
for name in sorted(rows):
    v = sorted(rows[name])
    print("   %-22s n=%-3d p95 %8.3f  max %8.3f" % (name, len(v), v[math.ceil(.95 * len(v)) - 1], v[-1]))
TIMINGS
else
  bad "launcher (exit $status)"; grep -E '^(STOP|FAIL)' "$log" || tail -3 "$log"
fi
# Nothing of either check is in the user's Preferences.
after=$(preferences)
if [[ $after == "$before" ]]; then
  ok "nothing written to the user's Preferences: $before files of test sessions before and after"
else
  bad "preferences domains of test sessions in the user's Preferences: $before before, $after after"
fi
rm -f "$log"
echo "$passed passed, $failed failed"
[[ $failed == 0 ]] || exit 1
[[ $skipped == 0 ]] || exit 3
