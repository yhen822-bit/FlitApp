#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
identity=$(git config --local --get flit.signingIdentity)
test -n "$identity"
root=$(mktemp -d)
root=$(cd "$root" && pwd -P)
cleanup() {
  if [[ -n "${server:-}" ]]; then
    kill "$server" 2>/dev/null || true
    wait "$server" 2>/dev/null || true
  fi
  local services=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework
  "$services/Support/lsregister" -u "$root/Flit.app" >/dev/null 2>&1 || true
  rm -rf "$root"
}
trap cleanup EXIT
src=Sources/Flit/Features/Updates
cd "$root"
mkdir -p download/v2.0.0
python3 -u - <<'PY' >port &
import http.server, os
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
        if self.path == '/latest':
            self.send_response(302)
            self.send_header('Location', f'http://127.0.0.1:{self.server.server_port}/tag/v2.0.0')
            self.end_headers()
        else:
            super().do_HEAD()
    def do_GET(self):
        assert 'Authorization' not in self.headers and 'Cookie' not in self.headers
        if os.path.exists('limited-download'):
            return self.limited(429)
        if self.path.endswith('.dmg'):
            with open('requests', 'a') as log:
                print(self.path, file=log)
        super().do_GET()
server = http.server.HTTPServer(('127.0.0.1', 0), Handler)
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
ditto "$app" files/Flit.app
plutil -replace CFBundleShortVersionString -string 2.0.0 files/Flit.app/Contents/Info.plist
package() {
  codesign -fs "$1" files/Flit.app
  file=download/v2.0.0/Flit-2.0.0-arm64.dmg
  hdiutil create -quiet -ov -fs HFS+ -format UDZO -srcfolder files "$file"
  echo "$(shasum -a 256 "$file" | cut -d' ' -f1)  Flit-2.0.0-arm64.dmg" >"$file.sha256"
}
upgrade() { "$app/Contents/MacOS/Flit" --upgrade "$@"; }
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
rm "$file"
upgrade >log && exit 1
grep -q unavailable log
echo 'PASS signature rejection and missing download'
package "$identity"
for mode in cancel disable tamper; do
  : >requests
  upgrade "$mode"
  test "$(wc -l <requests)" -eq 1
  test -z "$(find . -name '.flit-*')"
  test ! -e result
  echo "PASS $mode while waiting and cleanup"
done
touch broken
ditto "$app" original
for mode in auto manual auto; do
  : >requests
  expected=2.0.0
  if [[ -f broken ]]; then expected=1.0.0; fi
  upgrade "$mode"
  test "$(wc -l <requests)" -eq 1
  for i in {1..150}; do [[ -f result ]] && break; sleep .1; done
  test "$(cat result)" = "$expected:preserved"
  sleep 7
  codesign --verify --strict "$app"
  test -z "$(find . -name '.flit-*')"
  echo "PASS $mode restart $expected and preferences"
  if [[ $mode == manual ]]; then
    mv "$app" installed
    mv original "$app"
  fi
  rm -f broken result
done
