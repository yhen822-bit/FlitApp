#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bundle_id=org.yhen.flit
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
install -m 755 "$bin/Flit" "$app/Contents/MacOS/Flit"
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
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
identity=$(security find-identity -v -p codesigning | awk '/[0-9]+\) / && !/Developer ID Installer/ {if (!first) first=$2; if (/Apple Development/) dev=$2} END {print dev ? dev : first}')
codesign --force --sign "${FLIT_SIGN_IDENTITY:-${identity:--}}" "$app"
codesign --verify --strict --verbose "$app"
if [[ -e build/Flit.app ]]; then mv build/Flit.app "$stage/old.app"; fi
mv "$app" build/Flit.app
echo "Built build/Flit.app"
