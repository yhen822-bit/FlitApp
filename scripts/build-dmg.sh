#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/Flit.app
codesign --verify --strict --all-architectures "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
[[ $(lipo -archs "$app/Contents/MacOS/Flit") == arm64 ]]
while IFS= read -r -d '' file_path; do
  if [[ $(file -b "$file_path") == *Mach-O* ]]; then
    [[ $(lipo -archs "$file_path") == arm64 ]] || { echo "Unexpected architecture: $file_path" >&2; exit 1; }
  fi
done < <(find "$app" -type f -print0)
stage=$(mktemp -d build/dmg.XXXXXX)
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/files"
ditto "$app" "$stage/files/Flit.app"
ln -s /Applications "$stage/files/Applications"
name="Flit-$version-arm64.dmg"
hdiutil create -volname "Flit $version" -fs HFS+ -format UDZO -srcfolder "$stage/files" "$stage/$name"
hdiutil verify "$stage/$name"
mv "$stage/$name" build/
(cd build && shasum -a 256 "$name" > "$name.sha256")
