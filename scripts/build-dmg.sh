#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/Flit.app
codesign --verify --strict --all-architectures "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
lipo "$app/Contents/MacOS/Flit" -verify_arch arm64 x86_64
stage=$(mktemp -d build/dmg.XXXXXX)
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/files"
ditto "$app" "$stage/files/Flit.app"
ln -s /Applications "$stage/files/Applications"
name="Flit-$version-universal.dmg"
hdiutil create -volname "Flit $version" -fs HFS+ -format UDZO -srcfolder "$stage/files" "$stage/$name"
hdiutil verify "$stage/$name"
mv "$stage/$name" build/
(cd build && shasum -a 256 "$name" > "$name.sha256")
