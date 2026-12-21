#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/signing.sh
release_identity_available
identity=$FLIT_SIGNING_IDENTITY
root=$(mktemp -d)
root=$(cd "$root" && pwd -P)
cleanup() {
  # Keep the failing status: an unbound variable would otherwise report the cleanup result.
  local status=$?
  if [[ -n "${server:-}" ]]; then
    kill "$server" 2>/dev/null || true
    wait "$server" 2>/dev/null || true
  fi
  local services=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework
  "$services/Support/lsregister" -u "$root/Flit.app" >/dev/null 2>&1 || true
  rm -rf "$root"
  exit "$status"
}
trap cleanup EXIT
src=Sources/Flit/Features/Updates
cd "$root"
mkdir -p download/v2.0.0 download/v2.0.1
python3 -u - <<'PY' >port &
import http.server, os, time
class Handler(http.server.SimpleHTTPRequestHandler):
    def limited(self, code):
        self.send_response(code)
        self.send_header('Retry-After', '120')
        self.end_headers()
        if self.command == 'GET':
            self.wfile.write(b'x' * 8192)
    def do_HEAD(self):
        assert 'Authorization' not in self.headers and 'Cookie' not in self.headers
        if os.path.exists('limited-check'):
            return self.limited(403)
        if os.path.exists('down-check'):
            # A transient outage: no Retry-After, so it is not a server limit.
            self.send_response(503)
            return self.end_headers()
        if self.path == '/latest':
            tag = open('latest-tag').read().strip() if os.path.exists('latest-tag') else 'v2.0.0'
            self.send_response(302)
            self.send_header('Location', f'http://127.0.0.1:{self.server.server_port}/tag/{tag}')
            self.end_headers()
        else:
            super().do_HEAD()
    def do_GET(self):
        assert 'Authorization' not in self.headers and 'Cookie' not in self.headers
        if os.path.exists('limited-download'):
            return self.limited(429)
        if self.path.endswith('.dmg'):
            if os.path.exists('stall'):
                open('downloading', 'w').close()
                time.sleep(8)
                return
            with open('requests', 'a') as log:
                print(self.path, file=log)
        if self.path.endswith('.sha256'):
            with open('sums', 'a') as log:
                print(self.path, file=log)
        super().do_GET()
server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
print(server.server_port)
server.serve_forever()
PY
server=$!
cd - >/dev/null
for i in {1..100}; do [[ -s "$root/port" ]] && break; sleep .1; done
test -s "$root/port"
sed "s@https://github.com/yhen822-bit/FlitApp/releases/@http://127.0.0.1:$(cat "$root/port")/@" "$src/Release.swift" >"$root/Release.swift"
swiftc -swift-version 6 "$root/Release.swift" "$src/Installer.swift" "$src/Updates.swift" "$src/ReleaseNotes.swift" scripts/UpdateFixture.swift -o "$root/bin"
cp build/Flit.app/Contents/Info.plist "$root/Info.plist"
cd "$root"
app=Flit.app
mkdir -p "$app/Contents/MacOS" files
cp bin "$app/Contents/MacOS/Flit"
plutil -replace CFBundleIdentifier -string "org.example.fixture.$(uuidgen)" Info.plist
plutil -replace CFBundleShortVersionString -string 1.0.0 Info.plist
cp Info.plist "$app/Contents/"
codesign -fs "$identity" "$app"
ditto "$app" original
ditto "$app" files/Flit.app
plutil -replace CFBundleShortVersionString -string 2.0.0 files/Flit.app/Contents/Info.plist
# package <identity> [version]: a signed release image with its checksum file.
package() {
  local version=${2:-2.0.0}
  local file="download/v$version/Flit-$version-arm64.dmg"
  codesign -fs "$1" files/Flit.app
  hdiutil create -quiet -ov -fs HFS+ -format UDZO -srcfolder files "$file"
  echo "$(shasum -a 256 "$file" | cut -d' ' -f1)  Flit-$version-arm64.dmg" >"$file.sha256"
}
upgrade() { "$app/Contents/MacOS/Flit" --upgrade "$@"; }
# Waits for the relaunched app, then for the finishing process to clean up.
finished() {
  for i in {1..200}; do [[ -f result ]] && break; sleep .1; done
  test "$(cat result)" = "$1"
  sleep 7
  codesign --verify --strict "$app"
  test -z "$(find . -name '.flit-*')"
}
# Puts the untouched 1.0.0 app back for the next round.
reset() {
  rm -rf "$app" result state notice
  ditto original "$app"
}
count() { wc -l <"$1" | tr -d ' '; }
package -
for endpoint in check download; do
  touch "limited-$endpoint"
  upgrade >log && exit 1
  grep -q "limited $endpoint" log
  rm "limited-$endpoint"
done
echo 'PASS 403 check and 429 download'
upgrade >log && exit 1
cat log
grep -q invalid log
grep -q "progress complete" log
rm download/v2.0.0/Flit-2.0.0-arm64.dmg
upgrade >log && exit 1
grep -q unavailable log
echo 'PASS signature rejection and missing download'
package "$identity"
file=download/v2.0.0/Flit-2.0.0-arm64.dmg
touch stall
upgrade stall
rm stall downloading
echo 'PASS cancelled stalled eight-second download in under two seconds'
for mode in cancel disable tamper; do
  : >requests
  upgrade "$mode"
  test "$(count requests)" -eq 1
  test ! -e result
  echo "PASS $mode while waiting and cleanup"
done
upgrade manual-schedule >log
grep -q "kept the automatic schedule" log
upgrade backoff >log
grep -q "backed off and recovered" log
echo 'PASS manual schedule, transient backoff'
# A checksum that does not match stops the install; only the button retries.
cp "$file.sha256" good.sha256
echo "0000000000000000000000000000000000000000000000000000000000000000  Flit-2.0.0-arm64.dmg" >"$file.sha256"
: >requests
upgrade corrupt
finished 2.0.0:preserved
test "$(count requests)" -eq 2
cp good.sha256 "$file.sha256"
echo 'PASS corrupt checksum stopped, deliberate retry installed'
reset
# A manual check with idle install on installs under the idle rule and confirms once.
: >requests
: >sums
upgrade manual-auto
finished 2.0.0:preserved
test "$(count requests)" -eq 1
test "$(cat notice)" = 2.0.0
grep -q '^-|-' state
echo 'PASS manual check with idle install, one confirmation'
reset
# Quitting while waiting keeps the copy: the relaunch verifies it and never downloads again.
: >requests
: >sums
upgrade resume-wait
test "$(find . -maxdepth 1 -name '.flit-*' | wc -l | tr -d ' ')" -eq 1
upgrade resume-run
finished 2.0.0:preserved
test "$(count requests)" -eq 1
test "$(count sums)" -eq 2
test "$(cat notice)" = 2.0.0
echo 'PASS relaunch resumed the verified copy without a second download'
reset
: >requests
upgrade resume-wait
echo broken >.flit-*/package.dmg
upgrade resume-run
finished 2.0.0:preserved
test "$(count requests)" -eq 2
echo 'PASS relaunch downloaded again after the retained package changed'
reset
# A newer release while waiting replaces the stale request.
plutil -replace CFBundleShortVersionString -string 2.0.1 files/Flit.app/Contents/Info.plist
package "$identity" 2.0.1
: >requests
upgrade resume-wait
echo v2.0.1 >latest-tag
upgrade resume-run
finished 2.0.1:preserved
test "$(grep -c 'v2.0.0/Flit-2.0.0-arm64.dmg' requests)" -eq 1
test "$(grep -c 'v2.0.1/Flit-2.0.1-arm64.dmg' requests)" -eq 1
test "$(cat notice)" = 2.0.1
rm latest-tag
echo 'PASS relaunch installed the newer release instead of the stale copy'
reset
# A new version that cannot start is rolled back once and never repeated.
ditto "$app" original
touch broken
: >requests
upgrade auto
finished 1.0.0:preserved
# The relaunched version is not due for another check: it only records the rollback.
grep -q '^-|v2.0.0|false|更新未成功' state
test "$(count requests)" -eq 1
echo 'PASS rollback disabled the rejected package without a loop'
rm -f broken result state
touch late
: >requests
upgrade auto
finished 1.0.0:preserved
test -f observed
test ! -f notice
grep -q '^-|v2.0.0|false|更新未成功' state
test "$(count requests)" -eq 1
echo 'PASS late exit during observation rolled back without a success notice'
rm -f late result state
for mode in manual auto; do
  : >requests
  upgrade "$mode"
  finished 2.0.0:preserved
  test "$(count requests)" -eq 1
  echo "PASS $mode restart and preferences"
  reset
done
