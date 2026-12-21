# Release signing pins and checks. Source this file from scripts; never run it.
#
# macOS matches several of its grants against an app's bundle identifier and designated
# requirement, so a release signed with another certificate, another identifier or ad-hoc can be
# treated as a different app and ask again. These pins stop such a change from happening by
# accident. They do not promise that macOS keeps every grant, and permissions such as access to
# Chrome bookmarks follow separate system rules.
#
# The values are public: each is embedded in every signed bundle. The private key never is.

readonly FLIT_BUNDLE_ID=org.yhen.flit
# Keychain identity of the release certificate: the SHA-1 of the leaf certificate.
readonly FLIT_SIGNING_IDENTITY=1B8218E0EDC071934E6469E39B6A8DF4BEC68547
# SHA-256 of the leaf certificate, DER encoded.
readonly FLIT_SIGNING_CERT_SHA256=f54c2da1a632412f892d69dd53a40b6a7c7cf293d321293ab546f59fb7ef0164
# The designated requirement of release 0.5.16, as codesign -d -r- prints it.
readonly FLIT_REQUIREMENT='identifier "org.yhen.flit" and certificate leaf = H"1b8218e0edc071934e6469e39b6a8df4bec68547"'

signing_fail() { echo "$1" >&2; return 1; }

# release_identity_available: fails unless the pinned identity is a valid signing identity.
release_identity_available() {
  security find-identity -v -p codesigning | awk -v id="$FLIT_SIGNING_IDENTITY" \
    'toupper($2) == id { found=1 } END { exit !found }' ||
    { signing_fail "Release signing identity $FLIT_SIGNING_IDENTITY is missing or not valid. Check the login keychain."; return 1; }
}

# signing_field <app> <prefix>: the line `codesign -d` prints after the prefix, such as "CDHash="
# or "designated => ". Empty for an unsigned bundle.
signing_field() {
  codesign -d --verbose=4 -r- "$1" 2>&1 | sed -n "s/^$2//p" | head -1 || true
}

# leaf_sha256 <app>: SHA-256 of the embedded leaf certificate. Empty without a certificate.
leaf_sha256() {
  local dir
  dir=$(mktemp -d "${TMPDIR:-/tmp}/flit-leaf.XXXXXX") || return 1
  codesign -d --extract-certificates="$dir/leaf" "$1" >/dev/null 2>&1 || true
  openssl dgst -sha256 "$dir/leaf0" 2>/dev/null | awk '{print $NF}' || true
  rm -rf "$dir"
}

# verify_release_app <app>: fails with the reason unless the bundle is intact and signed exactly
# like the official release.
verify_release_app() {
  local app=$1
  [[ -d $app ]] || { signing_fail "$app: not an application bundle"; return 1; }
  [[ $(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null) == "$FLIT_BUNDLE_ID" ]] ||
    { signing_fail "$app: bundle identifier is not $FLIT_BUNDLE_ID"; return 1; }
  codesign --verify --strict --all-architectures "$app" 2>/dev/null ||
    { signing_fail "$app: unsigned, modified or broken signature"; return 1; }
  [[ $(signing_field "$app" 'Identifier=') == "$FLIT_BUNDLE_ID" ]] ||
    { signing_fail "$app: signed as $(signing_field "$app" 'Identifier=')"; return 1; }
  [[ $(signing_field "$app" 'designated => ') == "$FLIT_REQUIREMENT" ]] ||
    { signing_fail "$app: designated requirement is $(signing_field "$app" 'designated => ')"; return 1; }
  codesign --verify -R "=$FLIT_REQUIREMENT" "$app" 2>/dev/null ||
    { signing_fail "$app: does not satisfy the release requirement"; return 1; }
  [[ $(leaf_sha256 "$app") == "$FLIT_SIGNING_CERT_SHA256" ]] ||
    { signing_fail "$app: signed with another certificate"; return 1; }
}

# write_release_receipt <receipt> <app> <commit>: what an official build signed, and from where.
write_release_receipt() {
  {
    echo "commit=$3"
    echo "version=$(plutil -extract CFBundleShortVersionString raw "$2/Contents/Info.plist")"
    echo "build=$(plutil -extract CFBundleVersion raw "$2/Contents/Info.plist")"
    echo "cdhash=$(signing_field "$2" 'CDHash=')"
  } >"$1"
}

# receipt_value <receipt> <key>
receipt_value() { sed -n "s/^$2=//p" "$1" | head -1; }

# verify_release_build <app> <receipt>: the bundle passes verification and is the official build
# of the current commit, as build-app.sh recorded. Stops an older or a replaced bundle.
verify_release_build() {
  local app=$1 receipt=$2 commit
  [[ -f $receipt ]] ||
    { signing_fail "$receipt: missing. Run scripts/build-app.sh for the current commit."; return 1; }
  commit=$(git rev-parse HEAD 2>/dev/null) ||
    { signing_fail "Release packaging requires a git checkout."; return 1; }
  [[ $(receipt_value "$receipt" commit) == "$commit" ]] ||
    { signing_fail "$receipt: built from $(receipt_value "$receipt" commit), HEAD is $commit. Rebuild."; return 1; }
  verify_release_app "$app" || return 1
  [[ $(receipt_value "$receipt" cdhash) == "$(signing_field "$app" 'CDHash=')" ]] ||
    { signing_fail "$app: does not match the bundle recorded in $receipt. Rebuild."; return 1; }
  [[ $(receipt_value "$receipt" version) == "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" ]] ||
    { signing_fail "$app: version differs from $receipt. Rebuild."; return 1; }
}

# verify_release_image <dmg> [app]: the Flit.app inside an image passes verification and, when an
# app is given, is file-identical to it. The image is mounted read-only and always detached.
verify_release_image() {
  local dmg=$1 app=${2:-} mount status=0
  hdiutil verify -quiet "$dmg" 2>/dev/null || { echo "$dmg: image checksum failed" >&2; return 1; }
  mount=$(mktemp -d "${TMPDIR:-/tmp}/flit-image.XXXXXX") || return 1
  if ! hdiutil attach -nobrowse -quiet -readonly -noverify -mountpoint "$mount" "$dmg" >/dev/null 2>&1; then
    rmdir "$mount" 2>/dev/null || true
    echo "$dmg: cannot mount" >&2
    return 1
  fi
  # No failing command below may exit before the detach: keep the status and report it at the end.
  verify_release_app "$mount/Flit.app" || status=1
  if [[ $status == 0 && -n $app ]] && ! diff -r "$app" "$mount/Flit.app" >/dev/null 2>&1; then
    echo "$dmg: contents differ from $app" >&2
    status=1
  fi
  hdiutil detach -quiet "$mount" >/dev/null 2>&1 || hdiutil detach -force -quiet "$mount" >/dev/null 2>&1 || true
  rmdir "$mount" 2>/dev/null || true
  return $status
}
