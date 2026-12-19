#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bundle_id=org.yhen.flit
identity=${FLIT_SIGN_IDENTITY:-}
if [[ -z "$identity" ]] && git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  identity=$(git config --local --get flit.signingIdentity) || {
    result=$?
    if [[ $result -ne 1 ]]; then exit "$result"; fi
  }
  if [[ -n "$identity" ]]; then
    if [[ ! "$identity" =~ ^[0-9a-fA-F]{40}$ ]] ||
      ! security find-identity -v -p codesigning | awk -v id="$identity" \
        'toupper($2) == toupper(id) { found=1 } END { exit !found }'; then
      echo "Pinned Flit signing identity unavailable. Check the login keychain and flit.signingIdentity." >&2
      exit 1
    fi
  fi
fi
if [[ -z "$identity" ]]; then
  identity=$(security find-identity -v -p codesigning | awk '
    /[0-9]+\) / && !/Developer ID Installer/ {
      if (!first) first=$2
      if (/Apple Development/) dev=$2
    }
    END {print dev ? dev : first}')
fi

swift build -c release
bin=$(swift build -c release --show-bin-path)
mkdir -p build
stage=$(mktemp -d build/stage.XXXXXX)
trap 'rm -rf "$stage"' EXIT
app="$stage/Flit.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
mkdir -p "$stage/Flit.iconset"
swift scripts/icon.swift "$stage/Flit.iconset"
iconutil -c icns "$stage/Flit.iconset" -o "$app/Contents/Resources/Flit.icns"
if [[ "${FLIT_UNIVERSAL:-0}" == 1 ]]; then
  other=x86_64
  if [[ "$(uname -m)" == x86_64 ]]; then other=arm64; fi
  args=(--arch "$other" -c release --scratch-path "build/cross-$other")
  swift build "${args[@]}"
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
<key>CFBundleShortVersionString</key><string>0.2.22</string>
<key>CFBundleVersion</key><string>29</string>
<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign "${identity:--}" "$app"
codesign --verify --strict --verbose "$app"
if [[ -e build/Flit.app ]]; then mv build/Flit.app "$stage/old.app"; fi
mv "$app" build/Flit.app
echo "Built build/Flit.app"
