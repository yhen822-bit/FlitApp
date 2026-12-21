#!/bin/bash
# Reproducible checks for the release signing pins. Needs an official build (scripts/build-app.sh)
# and the release key, because the fixtures are signed again with the release certificate.
#
# Nothing here writes into the real build directory. Every check that could damage a build runs
# in a private copy: a local clone of this repository with the working-tree scripts, plus copies
# of build/Flit.app and its receipt. The real bundle, receipt, images and local builds are only
# read, and their hashes are compared at the end. A failed setup step exits at once.
# Optional arguments are earlier releases, as .app bundles or .dmg images: the build and each of
# them must satisfy the other's requirement, which is what macOS matches grants against.
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/Flit.app
receipt=$app.signing
[[ -d $app && -f $receipt ]] || { echo "Run scripts/build-app.sh first." >&2; exit 1; }
source scripts/signing.sh

# build_hashes: the official bundle, receipt, images and local builds in the real build directory.
build_hashes() {
  local path
  for path in build/Flit.app build/Flit.app.signing build/local build/Flit-*-arm64.dmg \
    build/Flit-*-arm64.dmg.sha256; do
    [[ -e $path ]] || continue
    find "$path" -exec stat -f '%N %HT %z %m' {} + | sort
    find "$path" -type f -exec shasum -a 256 {} + | sort
  done
}
before=$(build_hashes)
root=$PWD
release_identity_available || exit 1

work=$(mktemp -d "${TMPDIR:-/tmp}/flit-signing-check.XXXXXX")
cleanup() {
  local status=$?
  trap - EXIT
  for mount in "$work"/mnt-*; do
    [[ -d $mount ]] && hdiutil detach -quiet "$mount" >/dev/null 2>&1 || true
  done
  [[ $(basename "$work") == flit-signing-check.* ]] && rm -rf "$work"
  exit "$status"
}
trap cleanup EXIT
git clone --quiet --local --no-hardlinks "$root" "$work/repo"
ditto scripts "$work/repo/scripts"
mkdir "$work/repo/build" "$work/fixtures"
ditto "$app" "$work/repo/build/Flit.app"
cp "$receipt" "$work/repo/build/"
cd "$work/repo"

passed=0
failed=0
ok() { echo "PASS $1"; passed=$((passed + 1)); }
bad() { echo "FAIL $1" >&2; failed=$((failed + 1)); }

# expect <label> accept|reject <command...>: the command's outcome, with its reason on a mismatch.
expect() {
  local label=$1 want=$2 got out
  shift 2
  if out=$("$@" 2>&1); then got=accept; else got=reject; fi
  if [[ $got == "$want" ]]; then ok "$label"; else bad "$label: expected $want, got $got ($out)"; fi
}

# fixture <name> <codesign arguments...>: a copy of the official bundle, signed again.
fixture() {
  local name=$1
  ditto "$app" "$work/fixtures/$name"
  shift
  codesign --force --sign "$@" "$work/fixtures/$name" 2>/dev/null || bad "could not sign the $name fixture"
}

echo "== positive: official build"
expect "official bundle" accept verify_release_app "$app"
expect "receipt of the current commit" accept verify_release_build "$app" "$receipt"
cdhash=$(signing_field "$app" 'CDHash=')
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
image="build/Flit-$version-arm64.dmg"

# A later build by the same certificate: another CDHash, the same identity.
ditto "$app" "$work/fixtures/Later.app"
plutil -replace CFBundleVersion -string later "$work/fixtures/Later.app/Contents/Info.plist"
codesign --force --sign "$FLIT_SIGNING_IDENTITY" "$work/fixtures/Later.app" 2>/dev/null
if [[ $(signing_field "$work/fixtures/Later.app" 'CDHash=') != "$cdhash" ]]; then
  ok "a later build by the release certificate has another CDHash"
else bad "the later build repeats the CDHash"; fi
expect "a later build by the release certificate" accept verify_release_app "$work/fixtures/Later.app"
expect "the build satisfies the later build's requirement" accept codesign --verify \
  -R "=$(signing_field "$work/fixtures/Later.app" 'designated => ')" "$app"
expect "the later build satisfies the build's requirement" accept codesign --verify \
  -R "=$FLIT_REQUIREMENT" "$work/fixtures/Later.app"

# reference_app <path> <mount>: an app bundle, or the Flit.app inside an image mounted there.
reference_app() {
  local path=$1 mount=$2
  if [[ -d $path ]]; then echo "$path"; return; fi
  mkdir "$mount" || return 1
  hdiutil attach -nobrowse -quiet -readonly -noverify -mountpoint "$mount" "$path" >/dev/null 2>&1 || return 1
  echo "$mount/Flit.app"
}
references=0
for reference in "$@"; do
  [[ $reference == /* ]] || reference=$root/$reference
  references=$((references + 1))
  if ! reference_bundle=$(reference_app "$reference" "$work/mnt-reference-$references"); then
    bad "cannot open $reference"
    continue
  fi
  if ! reference_version=$(plutil -extract CFBundleShortVersionString raw "$reference_bundle/Contents/Info.plist"); then
    bad "$reference: not an application bundle"
    continue
  fi
  reference_requirement=$(signing_field "$reference_bundle" 'designated => ')
  if [[ $reference_requirement != "$FLIT_REQUIREMENT" ]]; then
    bad "$reference ($reference_version): designated requirement is $reference_requirement"
    continue
  fi
  expect "release $reference_version passes the release checks" accept verify_release_app "$reference_bundle"
  expect "the build satisfies the requirement of release $reference_version" accept \
    codesign --verify -R "=$reference_requirement" "$app"
  expect "release $reference_version satisfies the build's requirement" accept \
    codesign --verify -R "=$FLIT_REQUIREMENT" "$reference_bundle"
done

echo "== negative: other signatures"
fixture Adhoc.app -
ditto "$app" "$work/fixtures/Unsigned.app"
codesign --remove-signature "$work/fixtures/Unsigned.app" 2>/dev/null
# Signed with the release certificate, but for another identifier.
ditto "$app" "$work/fixtures/Clone.app"
plutil -replace CFBundleIdentifier -string "$FLIT_BUNDLE_ID.clone" "$work/fixtures/Clone.app/Contents/Info.plist"
codesign --force --sign "$FLIT_SIGNING_IDENTITY" "$work/fixtures/Clone.app" 2>/dev/null ||
  bad "could not sign the Clone fixture"
# Signed by the release certificate, but designated by identifier only.
fixture Weak.app "$FLIT_SIGNING_IDENTITY" -r '=designated => identifier "org.yhen.flit"'
ditto "$app" "$work/fixtures/Tampered.app"
plutil -replace CFBundleName -string Impostor "$work/fixtures/Tampered.app/Contents/Info.plist"
expect "ad-hoc signature" reject verify_release_app "$work/fixtures/Adhoc.app"
expect "no signature" reject verify_release_app "$work/fixtures/Unsigned.app"
expect "another bundle identifier" reject verify_release_app "$work/fixtures/Clone.app"
expect "weaker designated requirement" reject verify_release_app "$work/fixtures/Weak.app"
expect "modified after signing" reject verify_release_app "$work/fixtures/Tampered.app"
# No second certificate is available, so the same comparison runs with the expected leaf hash
# changed: a bundle signed with another certificate fails exactly here.
sed "s/^readonly FLIT_SIGNING_CERT_SHA256=.*/readonly FLIT_SIGNING_CERT_SHA256=$(printf '%064d' 0)/" \
  scripts/signing.sh >"$work/other-certificate.sh"
expect "another certificate" reject bash -c \
  "source '$work/other-certificate.sh'; verify_release_app '$app'"

echo "== negative: receipts"
expect "missing receipt" reject verify_release_build "$app" "$work/missing.signing"
sed "s/^commit=.*/commit=0000000000000000000000000000000000000000/" "$receipt" >"$work/other-commit.signing"
sed "s/^cdhash=.*/cdhash=0000000000000000000000000000000000000000/" "$receipt" >"$work/other-bundle.signing"
expect "receipt of another commit" reject verify_release_build "$app" "$work/other-commit.signing"
expect "receipt of another bundle" reject verify_release_build "$app" "$work/other-bundle.signing"
expect "ad-hoc bundle with the official receipt" reject verify_release_build "$work/fixtures/Adhoc.app" "$receipt"

echo "== negative: images"
mkdir -p "$work/adhoc-image/files" "$work/other-image/files"
ditto "$work/fixtures/Adhoc.app" "$work/adhoc-image/files/Flit.app"
ditto "$work/fixtures/Later.app" "$work/other-image/files/Flit.app"
hdiutil create -quiet -fs HFS+ -format UDZO -srcfolder "$work/adhoc-image/files" "$work/adhoc.dmg"
hdiutil create -quiet -fs HFS+ -format UDZO -srcfolder "$work/other-image/files" "$work/other.dmg"
expect "image with an ad-hoc bundle" reject verify_release_image "$work/adhoc.dmg"
expect "image that differs from the build" reject verify_release_image "$work/other.dmg" "$app"
expect "the same image without a build to compare" accept verify_release_image "$work/other.dmg"

echo "== scripts: official channel, inside the private copy"
mv "$app" "$work/fixtures/Flit.app"
mv "$receipt" "$work/fixtures/Flit.app.signing"
expect "build-dmg.sh without an official build" reject scripts/build-dmg.sh
ditto "$work/fixtures/Adhoc.app" "$app"
cp "$work/fixtures/Flit.app.signing" "$receipt"
expect "build-dmg.sh with an ad-hoc bundle" reject scripts/build-dmg.sh
ditto "$work/fixtures/Flit.app" "$app"
cp "$work/other-commit.signing" "$receipt"
expect "build-dmg.sh with a stale receipt" reject scripts/build-dmg.sh
ditto "$work/fixtures/Later.app" "$app"
cp "$work/fixtures/Flit.app.signing" "$receipt"
expect "build-dmg.sh with a replaced bundle" reject scripts/build-dmg.sh
if ls build/Flit-*-arm64.dmg >/dev/null 2>&1; then bad "a rejected build left an image"; else ok "rejected builds left no image"; fi
ditto "$work/fixtures/Flit.app" "$app"
cp "$work/fixtures/Flit.app.signing" "$receipt"
expect "FLIT_SIGN_IDENTITY=- on the official build" reject env FLIT_SIGN_IDENTITY=- scripts/build-app.sh
expect "another FLIT_SIGN_IDENTITY on the official build" reject \
  env FLIT_SIGN_IDENTITY=1111111111111111111111111111111111111111 scripts/build-app.sh
mkdir "$work/bin"
printf '#!/bin/bash\necho "  0 valid identities found"\n' >"$work/bin/security"
chmod 755 "$work/bin/security"
expect "release certificate missing from the keychain" reject env PATH="$work/bin:$PATH" scripts/build-app.sh
if [[ $(cat "$receipt") == "$(cat "$work/fixtures/Flit.app.signing")" && $(signing_field "$app" 'CDHash=') == "$cdhash" ]]; then
  ok "rejected builds left the bundle and receipt untouched"
else bad "the bundle or receipt changed"; fi
expect "build-dmg.sh with the official build" accept scripts/build-dmg.sh
expect "image holds the verified build" accept verify_release_image "$image" "$app"
(cd build && shasum -a 256 -c "$(basename "$image").sha256") >/dev/null 2>&1 &&
  ok "image checksum file" || bad "image checksum file"

if [[ "$(cd "$root" && build_hashes)" == "$before" ]]; then
  ok "real build directory untouched"
else bad "real build directory changed"; fi
echo "$passed passed, $failed failed"
[[ $failed == 0 ]]
