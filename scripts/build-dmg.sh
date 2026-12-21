#!/bin/bash
# Packages build/Flit.app as a release image. The bundle is verified here again rather than
# trusted from the build: it must pass the release signature checks and carry the receipt of an
# official build of the current commit. The finished image is mounted, checked the same way and
# compared with the bundle before it is kept. A failure leaves no image behind.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/signing.sh
app=build/Flit.app
verify_release_build "$app" "$app.signing"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
[[ $(lipo -archs "$app/Contents/MacOS/Flit") == arm64 ]]
while IFS= read -r -d '' file_path; do
  if [[ $(file -b "$file_path") == *Mach-O* ]]; then
    [[ $(lipo -archs "$file_path") == arm64 ]] || { echo "Unexpected architecture: $file_path" >&2; exit 1; }
  fi
done < <(find "$app" -type f -print0)
name="Flit-$version-arm64.dmg"
stage=$(mktemp -d build/dmg.XXXXXX)
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/files"
ditto "$app" "$stage/files/Flit.app"
ln -s /Applications "$stage/files/Applications"
hdiutil create -volname "Flit $version" -fs HFS+ -format UDZO -srcfolder "$stage/files" "$stage/$name"
verify_release_image "$stage/$name" "$app"
mv "$stage/$name" build/
(cd build && shasum -a 256 "$name" > "$name.sha256" && shasum -a 256 -c "$name.sha256")
echo "Built build/$name with the release signature verified inside the image"
