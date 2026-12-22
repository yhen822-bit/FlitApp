#!/bin/bash
# Official build. Always signed with the release certificate pinned in scripts/signing.sh: no
# argument, environment variable or local configuration selects another identity, and a missing
# certificate fails the build instead of falling back to another one or to ad-hoc.
# A developer build for machines without the release key: scripts/build-app.sh --local [identity].
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/signing.sh
bundle_id=$FLIT_BUNDLE_ID

# assemble <stage>: builds a release binary and stages an unsigned Flit.app there.
assemble() {
  local stage=$1
  local app="$1/Flit.app"
  swift build -c release
  local bin
  bin=$(swift build -c release --show-bin-path)
  mkdir -p "$app/Contents/"{MacOS,Resources}
  mkdir -p "$stage/Flit.iconset"
  swift scripts/icon.swift "$stage/Flit.iconset"
  iconutil -c icns "$stage/Flit.iconset" -o "$app/Contents/Resources/Flit.icns"
  if [[ "${FLIT_UNIVERSAL:-0}" == 1 ]]; then
    local other=x86_64
    if [[ "$(uname -m)" == x86_64 ]]; then other=arm64; fi
    local args=(--arch "$other" -c release --scratch-path "build/cross-$other")
    swift build "${args[@]}"
    local cross
    cross=$(swift build "${args[@]}" --show-bin-path)
    lipo -create "$bin/Flit" "$cross/Flit" -output "$app/Contents/MacOS/Flit"
    chmod 755 "$app/Contents/MacOS/Flit"
  else
    install -m 755 "$bin/Flit" "$app/Contents/MacOS/Flit"
  fi
  strip -x "$app/Contents/MacOS/Flit"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle_id</string>
<key>CFBundleIconFile</key><string>Flit.icns</string>
<key>CFBundleName</key><string>Flit</string>
<key>CFBundleExecutable</key><string>Flit</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.5.17</string>
<key>CFBundleVersion</key><string>53</string>
<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
  plutil -lint "$app/Contents/Info.plist"
}

# install_app <stage> <directory>: moves the staged bundle in, dropping the previous copy.
install_app() {
  local stage=$1 out=$2
  if [[ -e "$out/Flit.app" ]]; then mv "$out/Flit.app" "$stage/old.app"; fi
  mv "$stage/Flit.app" "$out/Flit.app"
}

# --local [identity]: a developer build, ad-hoc unless an identity is given. It lands in
# build/local and writes no receipt, so scripts/build-dmg.sh never packages it. macOS may treat
# an ad-hoc build as a new app after every rebuild and ask again for Accessibility and Screen
# Recording.
local_build() {
  local identity=${1:--}
  if [[ "$identity" != - ]]; then
    [[ "$identity" =~ ^[0-9a-fA-F]{40}$ ]] && security find-identity -v -p codesigning | awk -v id="$identity" \
      'toupper($2) == toupper(id) { found=1 } END { exit !found }' ||
      { echo "Signing identity unavailable. Check the login keychain." >&2; exit 1; }
  fi
  mkdir -p build/local
  stage=$(mktemp -d build/local/stage.XXXXXX)
  trap 'rm -rf "$stage"' EXIT
  assemble "$stage"
  codesign --force --sign "$identity" "$stage/Flit.app"
  codesign --verify --strict "$stage/Flit.app"
  install_app "$stage" build/local
  echo "Built build/local/Flit.app with a local signature. Not a release build."
}

if [[ ${1:-} == --local ]]; then local_build "${2:-}"; exit; fi
[[ $# == 0 ]] || { echo "usage: scripts/build-app.sh [--local [identity]]" >&2; exit 2; }
if [[ -n "${FLIT_SIGN_IDENTITY:-}" ]]; then
  echo "FLIT_SIGN_IDENTITY is not honored: official builds always use the certificate pinned in scripts/signing.sh. Use --local for a local build." >&2
  exit 1
fi
release_identity_available
commit=$(git rev-parse HEAD 2>/dev/null) || { echo "Official builds require a git checkout." >&2; exit 1; }

app=build/Flit.app
receipt="$app.signing"
mkdir -p build
# A build that fails from here on must not leave the previous receipt behind.
rm -f "$receipt"
stage=$(mktemp -d build/stage.XXXXXX)
trap 'rm -rf "$stage"' EXIT
assemble "$stage"
codesign --force --sign "$FLIT_SIGNING_IDENTITY" "$stage/Flit.app"
verify_release_app "$stage/Flit.app"
install_app "$stage" build
write_release_receipt "$receipt" "$app" "$commit"
echo "Built $app from $commit with the release signature verified"
