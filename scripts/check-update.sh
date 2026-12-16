#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
identity=$(git config --local --get flit.signingIdentity)
test -n "$identity"
root=$(mktemp -d)
root=$(cd "$root" && pwd -P)
trap 'if [[ -n "${server:-}" ]]; then kill "$server"; wait "$server" 2>/dev/null || true; fi; rm -rf "$root"' EXIT
src=Sources/Flit/Features/Updates
cd "$root"
mkdir assets
python3 -u - <<'PY' >port &
import http.server
class Handler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        assert 'Authorization' not in self.headers and 'Cookie' not in self.headers
        super().do_GET()
server = http.server.HTTPServer(('127.0.0.1', 0), Handler)
print(server.server_port)
server.serve_forever()
PY
server=$!
cd - >/dev/null
for i in {1..100}; do [[ -s "$root/port" ]] && break; sleep .1; done
test -s "$root/port"
sed "s@https://api.github.com/repos/yhen822-bit/FlitApp/releases/@http://127.0.0.1:$(cat "$root/port")/@" "$src/Release.swift" >"$root/Release.swift"
swiftc -swift-version 6 "$root/Release.swift" "$src/Installer.swift" scripts/UpdateFixture.swift -o "$root/bin"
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
  hdiutil create -quiet -ov -fs HFS+ -format UDZO -srcfolder files assets/1.dmg
  mv assets/1.dmg assets/1
  echo "$(shasum -a 256 assets/1 | cut -d' ' -f1)  Flit-2.0.0-arm64.dmg" >assets/2
  echo '{"tag_name":"v2.0.0","draft":false,"prerelease":false,"assets":[{"name":"Flit-2.0.0-arm64.dmg","id":1,"size":'$(stat -f %z assets/1)'},{"name":"Flit-2.0.0-arm64.dmg.sha256","id":2,"size":'$(stat -f %z assets/2)'}]}' >latest
}
upgrade() { "$app/Contents/MacOS/Flit" --upgrade; }
package -
upgrade >log && exit 1
cat log
grep -q invalid log
grep -q "progress complete" log
rm assets/1
upgrade >log && exit 1
grep -q unavailable log
echo 'PASS signature rejection and missing download'
package "$identity"
touch broken
for expected in 1.0.0 2.0.0; do
  upgrade
  for i in {1..150}; do [[ -f result ]] && break; sleep .1; done
  test "$(cat result)" = "$expected:preserved"
  sleep 7
  codesign --verify --strict "$app"
  test -z "$(find . -name '.flit-*')"
  echo "PASS restart $expected and preferences"
  rm -f broken result
done
