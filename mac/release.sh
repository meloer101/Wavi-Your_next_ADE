#!/bin/bash
# The native app's release (PRD §6.21; CONTRIBUTING.md, 原生版发版): a universal Release archive exported for Developer
# ID, packaged as "Wavi Preview.app" in a dmg (for people) and a zip (for Sparkle), with the zip's EdDSA signature in
# appcast-item.json, which scripts/mac-appcast.mjs turns into the feed when the release is published.
#
#   mac/release.sh <version>             release-mac.yml on a `mac-v<version>` tag: notarizes and staples the app and
#                                         the dmg. Needs a "Developer ID Application" identity in the keychain,
#                                         NOTARY_KEY_PATH, APPLE_API_KEY_ID, APPLE_API_ISSUER and SPARKLE_ED_PRIVATE_KEY,
#                                         and refuses to run while project.yml's WAVI_SPARKLE_PUBLIC_KEY is empty.
#   mac/release.sh --dry-run [version]   The same without a secret: signed with this keychain's Developer ID when there
#                                         is one (ad hoc otherwise), not notarized, and with a throwaway EdDSA key
#                                         (removed from the keychain at once), its own bundle id (app.wavi.mac.dryrun)
#                                         and a feed on 127.0.0.1, it updates a copy of itself one build older with
#                                         sparkle-cli. Nothing is installed or launched.
#   mac/release.sh --sparkle-tools       Prints the folder of Sparkle's sign_update and generate_keys (fetched once).
#
# Output: mac/DerivedData/release/<version>-<time>/ (a new folder each run; CI reads it from $GITHUB_OUTPUT `dir`).
set -euo pipefail
cd "$(dirname "$0")"

SPARKLE_VERSION=2.11.0
# Sparkle-2.11.0.tar.xz from github.com/sparkle-project/Sparkle/releases (the digest GitHub lists for it).
SPARKLE_TOOLS_SHA256=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
# The 2.11.0 tag's source archive, for sparkle-cli, which Sparkle stopped shipping in 2.8 (dry run only).
SPARKLE_SOURCE_SHA256=ff582ca10279673c4525a0da14ba6715f65743c7a1bfe8308c9a2a993ef0e688
TEAM=U9XR52C9HW
MINIMUM_SYSTEM=26.0
DRYRUN_ID=app.wavi.mac.dryrun
DRYRUN_KEY_ACCOUNT=wavi-dryrun

fail() { echo "release.sh: $*" >&2; exit 1; }
step() { echo "== $*"; }

fetch() { # url file sha256
  curl -fsSL --retry 4 --retry-all-errors -o "$2" "$1"
  echo "$3  $2" | shasum -a 256 -c - >/dev/null || fail "$2: sha256 does not match"
}

sparkle_tools() {
  local dir="DerivedData/sparkle-$SPARKLE_VERSION"
  if [ ! -x "$dir/bin/sign_update" ]; then
    mkdir -p "$dir"
    fetch "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz" \
      "$dir/Sparkle.tar.xz" "$SPARKLE_TOOLS_SHA256"
    tar -xJf "$dir/Sparkle.tar.xz" -C "$dir" ./bin
  fi
  echo "$PWD/$dir/bin"
}

sparkle_cli() {
  local dir="DerivedData/sparkle-cli-$SPARKLE_VERSION"
  local cli="$dir/Build/Products/Release/sparkle.app/Contents/MacOS/sparkle"
  if [ ! -x "$cli" ]; then
    mkdir -p "$dir"
    fetch "https://github.com/sparkle-project/Sparkle/archive/refs/tags/$SPARKLE_VERSION.tar.gz" "$dir/source.tar.gz" \
      "$SPARKLE_SOURCE_SHA256"
    tar -xzf "$dir/source.tar.gz" -C "$dir"
    xcodebuild build -quiet -project "$dir/Sparkle-$SPARKLE_VERSION/Sparkle.xcodeproj" -scheme sparkle-cli \
      -configuration Release -destination 'generic/platform=macOS' -derivedDataPath "$dir" >"$dir/build.log" 2>&1 ||
      { tail -20 "$dir/build.log"; fail "sparkle-cli did not build"; }
  fi
  echo "$PWD/$cli"
}

plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || true; }

dry=0
case "${1:-}" in
  --sparkle-tools) sparkle_tools; exit 0 ;;
  --dry-run) dry=1; shift ;;
esac
version="${1:-}"
if [ -z "$version" ]; then
  [ $dry = 1 ] || fail "usage: mac/release.sh <version> | --dry-run [version] | --sparkle-tools"
  version="$(sed -n 's/^ *MARKETING_VERSION: "\(.*\)"$/\1/p' project.yml)"
fi
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] || fail "version $version is not x.y.z or x.y.z-suffix"
[ "$(git rev-parse --is-shallow-repository)" = false ] || fail "a shallow clone: the build number is the commit count"
build="$(git rev-list --count HEAD)"

run="$PWD/DerivedData/release/$version-$(date +%Y%m%d-%H%M%S)"
work="$run/work"
mkdir -p "$work"
if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "dir=$run" >>"$GITHUB_OUTPUT"; fi
tools="$(sparkle_tools)"

key_file=''
server=''
mounted=''
cleanup() {
  [ -n "$server" ] && kill "$server" 2>/dev/null || true
  [ -n "$mounted" ] && { hdiutil detach "$mounted" -quiet || hdiutil detach "$mounted" -force -quiet || true; }
  [ -n "$key_file" ] && rm -f "$key_file"
  if [ $dry = 1 ]; then
    # Only the dry run's own key and its own bundle id's defaults (sparkle-cli writes its check times there).
    security delete-generic-password -s https://sparkle-project.org -a "$DRYRUN_KEY_ACCOUNT" >/dev/null 2>&1 || true
    defaults delete "$DRYRUN_ID" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

# Signs with `sign_update`: an archive (prints its sparkle:edSignature and length) or a feed (embeds the signature).
ed_sign() {
  if [ $dry = 1 ]; then
    "$tools/sign_update" --ed-key-file "$key_file" "$@"
  else
    printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "$tools/sign_update" --ed-key-file - "$@"
  fi
}

settings=(MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$build" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="$TEAM")
if [ $dry = 1 ]; then
  identity="$(security find-identity -v -p codesigning | sed -n "s/.*\"\(Developer ID Application: [^\"]*($TEAM)\)\".*/\1/p" | head -1)"
  identity="${identity:--}"
  step "throwaway EdDSA key ($DRYRUN_KEY_ACCOUNT): made, exported, removed from the keychain"
  key_file="$work/dryrun-ed25519.key"
  "$tools/generate_keys" --account "$DRYRUN_KEY_ACCOUNT" >/dev/null
  "$tools/generate_keys" --account "$DRYRUN_KEY_ACCOUNT" -x "$key_file" >/dev/null
  public_key="$("$tools/generate_keys" --account "$DRYRUN_KEY_ACCOUNT" -p)"
  security delete-generic-password -s https://sparkle-project.org -a "$DRYRUN_KEY_ACCOUNT" >/dev/null
  if security find-generic-password -s https://sparkle-project.org -a "$DRYRUN_KEY_ACCOUNT" >/dev/null 2>&1; then
    fail "the throwaway key is still in the keychain"
  fi
  port=$((20000 + RANDOM % 20000))
  feed_url="http://127.0.0.1:$port/preview.xml"
  bundle_id="$DRYRUN_ID"
  settings+=(WAVI_BUNDLE_ID="$DRYRUN_ID" WAVI_FEED_URL="$feed_url" WAVI_SPARKLE_PUBLIC_KEY="$public_key")
else
  public_key="$(sed -n 's/^ *WAVI_SPARKLE_PUBLIC_KEY: *"\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' project.yml)"
  [ -n "$public_key" ] || fail "WAVI_SPARKLE_PUBLIC_KEY in mac/project.yml is empty: no release without the update key (CONTRIBUTING.md, 原生版发版)"
  for name in NOTARY_KEY_PATH APPLE_API_KEY_ID APPLE_API_ISSUER SPARKLE_ED_PRIVATE_KEY; do
    [ -n "${!name:-}" ] || fail "$name is not set"
  done
  grep -q "\"Developer ID Application: .*($TEAM)\"" <<<"$(security find-identity -v -p codesigning)" ||
    fail "no Developer ID Application identity of team $TEAM in the keychain"
  identity="Developer ID Application"
  feed_url="https://wavi.autos/appcast/preview.xml"
  bundle_id="app.wavi.mac.dev"
fi
settings+=("CODE_SIGN_IDENTITY=$identity")
echo "version $version, build $build, signed by ${identity/#-/ad hoc}, output $run"

step "archive (universal, Release)"
./fetch-vendor.sh >/dev/null
xcodegen --quiet
archive="$work/WaviMac.xcarchive"
xcodebuild archive -project WaviMac.xcodeproj -scheme WaviMac -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$archive" -derivedDataPath DerivedData/release-build \
  "${settings[@]}" >"$work/archive.log" 2>&1 || { grep -E 'error:' "$work/archive.log" | head -20; tail -20 "$work/archive.log"; fail "archive failed: $work/archive.log"; }

step "export"
if [ "$identity" = - ]; then
  # Developer ID export needs the certificate; ad hoc keeps the archive's own signatures.
  ditto "$archive/Products/Applications/WaviMac.app" "$work/export/WaviMac.app"
else
  xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist ExportOptions.plist \
    -exportPath "$work/export" >"$work/export.log" 2>&1 || { tail -20 "$work/export.log"; fail "export failed"; }
fi
app_name="$(plist "$work/export/WaviMac.app" CFBundleName)"
[ -n "$app_name" ] || fail "the exported app has no CFBundleName"
app="$run/$app_name.app"
ditto "$work/export/WaviMac.app" "$app"
asset="${app_name// /-}-$version"

step "names are ASCII (Finder rewrites others when copying, which breaks the seal)"
if (cd "$app" && find . -print) | LC_ALL=C grep '[^ -~]'; then fail "non-ASCII file names in the app"; fi

step "Info.plist"
expect() { # key value
  local got
  got="$(plist "$app" "$1")"
  [ "$got" = "$2" ] || fail "Info.plist $1 is '$got', expected '$2'"
  printf '  %-34s %s\n' "$1" "$got"
}
expect CFBundleIdentifier "$bundle_id"
expect CFBundleName "Wavi Preview"
expect CFBundleShortVersionString "$version"
expect CFBundleVersion "$build"
expect LSMinimumSystemVersion "$MINIMUM_SYSTEM"
expect SUFeedURL "$feed_url"
expect SUPublicEDKey "$public_key"
for key in SUEnableAutomaticChecks SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier; do
  expect "$key" true
done
for key in NSAppleEventsUsageDescription NSMicrophoneUsageDescription NSCameraUsageDescription; do
  [ -n "$(plist "$app" "$key")" ] || fail "Info.plist $key is empty"
  printf '  %-34s %s\n' "$key" "$(plist "$app" "$key")"
done
# Chinese is the development language (its text is the Info.plist's own); English comes from InfoPlist.xcstrings.
[ -n "$(plutil -extract NSMicrophoneUsageDescription raw "$app/Contents/Resources/en.lproj/InfoPlist.strings" 2>/dev/null)" ] ||
  fail "no English usage descriptions (en.lproj/InfoPlist.strings)"

step "every Mach-O: both architectures, signature"
codesign --verify --deep --strict "$app" || fail "codesign --verify --deep --strict failed"
count=0
while IFS= read -r -d '' file; do
  # Not `| grep -q`: with pipefail a match can end in SIGPIPE, and the file would be skipped.
  [[ "$(file -b "$file")" == *Mach-O* ]] || continue
  count=$((count + 1))
  archs="$(lipo -archs "$file")"
  [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]] || fail "$file: architectures $archs"
  info="$(codesign -dv --verbose=4 "$file" 2>&1)" || fail "$file: not signed"
  flags="$(sed -n 's/^CodeDirectory .*flags=\(0x[0-9a-f]*([^)]*)\).*/\1/p' <<<"$info")"
  if [ "$identity" = - ]; then
    signer="ad hoc"
    grep -q '^Signature=adhoc' <<<"$info" || fail "$file: not ad hoc signed"
    stamp="none (ad hoc)"
  else
    signer="$(sed -n 's/^Authority=\(Developer ID Application: .*\)/\1/p' <<<"$info")"
    [ -n "$signer" ] || fail "$file: not signed with a Developer ID Application certificate"
    [ "$(sed -n 's/^TeamIdentifier=//p' <<<"$info")" = "$TEAM" ] || fail "$file: team is not $TEAM"
    stamp="$(sed -n 's/^Timestamp=//p' <<<"$info")"
    [ -n "$stamp" ] || fail "$file: no secure timestamp"
  fi
  [[ "$flags" == *runtime* ]] || fail "$file: hardened runtime is off ($flags)"
  printf '  %s\n    %s | %s | flags %s | timestamp %s\n' "${file#"$run"/}" "$archs" "$signer" "$flags" "$stamp"
done < <(find "$app" -type f -print0)
echo "  $count Mach-O files"
for binary in "$app/Contents/MacOS/WaviMac" "$app/Contents/MacOS/WaviDaemon"; do
  entitlements="$(codesign -d --entitlements - --xml "$binary" 2>/dev/null)"
  for key in automation.apple-events device.audio-input device.camera; do
    grep -q "com.apple.security.$key" <<<"$entitlements" || fail "$binary: no com.apple.security.$key entitlement"
  done
  if grep -q 'get-task-allow' <<<"$entitlements"; then fail "$binary: get-task-allow (a debug signature)"; fi
done
echo "  entitlements of WaviMac and WaviDaemon: apple-events, audio-input, camera"

notarize() { # file
  local result status id
  result="$(xcrun notarytool submit "$1" --key "$NOTARY_KEY_PATH" --key-id "$APPLE_API_KEY_ID" \
    --issuer "$APPLE_API_ISSUER" --wait --timeout 45m --output-format json)" || true
  echo "$result"
  status="$(jq -r '.status // "no status"' <<<"$result" 2>/dev/null || echo 'no status')"
  if [ "$status" != Accepted ]; then
    id="$(jq -r '.id // empty' <<<"$result" 2>/dev/null || true)"
    [ -n "$id" ] && xcrun notarytool log "$id" --key "$NOTARY_KEY_PATH" --key-id "$APPLE_API_KEY_ID" \
      --issuer "$APPLE_API_ISSUER" || true
    fail "notarization of $1: $status"
  fi
}

if [ $dry = 0 ]; then
  step "notarize and staple the app"
  ditto -c -k --keepParent "$app" "$work/notarize.zip"
  notarize "$work/notarize.zip"
  xcrun stapler staple "$app"
else
  step "notarize: skipped (dry run)"
fi

step "dmg"
dmg="$run/$asset.dmg"
mkdir "$work/dmg"
ditto "$app" "$work/dmg/$app_name.app"
ln -s /Applications "$work/dmg/Applications"
hdiutil create -quiet -volname "$app_name" -srcfolder "$work/dmg" -fs HFS+ -format UDZO -ov "$dmg"
if [ "$identity" != - ]; then codesign --sign "$identity" --timestamp "$dmg"; fi
if [ $dry = 0 ]; then
  notarize "$dmg"
  xcrun stapler staple "$dmg"
fi
mounted="$work/mnt"
mkdir "$mounted"
hdiutil attach -quiet -nobrowse -readonly -noverify -mountpoint "$mounted" "$dmg"
contents="$(ls -A "$mounted" | LC_ALL=C sort | tr '\n' '|')"
[ "$contents" = "Applications|$app_name.app|" ] || fail "dmg holds '$contents'"
[ "$(readlink "$mounted/Applications")" = /Applications ] || fail "dmg: Applications is not a link to /Applications"
codesign --verify --deep --strict "$mounted/$app_name.app" || fail "dmg: the app's signature does not verify"
hdiutil detach "$mounted" -quiet
mounted=''
echo "  $(basename "$dmg"): $app_name.app, Applications → /Applications"

step "zip for Sparkle"
zip="$run/$asset.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
ditto -x -k "$zip" "$work/unzipped"
unzipped="$work/unzipped/$app_name.app"
for link in Contents/Frameworks/Sparkle.framework/Sparkle Contents/Frameworks/Sparkle.framework/Versions/Current; do
  [ -L "$unzipped/$link" ] || fail "zip: $link is not a symbolic link"
done
codesign --verify --deep --strict "$unzipped" || fail "zip: the app's signature does not verify"
if [ $dry = 0 ]; then xcrun stapler validate "$unzipped" || fail "zip: no stapled ticket"; fi
echo "  $(basename "$zip"): framework links kept, signature verifies"

step "EdDSA signature"
signed="$(ed_sign "$zip")"
signature="$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' <<<"$signed")"
length="$(sed -n 's/.*length="\([0-9]*\)".*/\1/p' <<<"$signed")"
[ -n "$signature" ] && [ -n "$length" ] || fail "sign_update gave '$signed'"
cat >"$run/appcast-item.json" <<EOF
{
  "version": "$build",
  "shortVersion": "$version",
  "length": $length,
  "edSignature": "$signature",
  "minimumSystemVersion": "$MINIMUM_SYSTEM",
  "bundleIdentifier": "$bundle_id",
  "feedUrl": "$feed_url",
  "file": "$(basename "$zip")"
}
EOF
node ../scripts/mac-appcast.mjs verify --item "$run/appcast-item.json" --archive "$zip" --public-key "$public_key" \
  --tag "mac-v$version"

step "dSYMs"
ditto -c -k --keepParent "$archive/dSYMs" "$run/$asset-dSYMs.zip"

if [ $dry = 1 ]; then
  step "update: build $((build - 1)) → $build with sparkle-cli from $feed_url"
  cli="$(sparkle_cli)"
  serve="$work/serve"
  mkdir "$serve"
  cp "$zip" "$serve/"
  node ../scripts/mac-appcast.mjs feed --item "$run/appcast-item.json" --url "http://127.0.0.1:$port/$(basename "$zip")" \
    --out "$serve/preview.xml"
  ed_sign "$serve/preview.xml"
  grep -q 'sparkle-signatures' "$serve/preview.xml" || fail "sign_update did not sign the feed"
  # The copy to update: this build, one build number older, signed again as the release was.
  old="$work/old/$app_name.app"
  ditto "$app" "$old"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $((build - 1))" "$old/Contents/Info.plist"
  stamp_flag=()
  [ "$identity" = - ] || stamp_flag=(--timestamp)
  codesign --force --options runtime --entitlements WaviMac/WaviMac.entitlements ${stamp_flag[@]+"${stamp_flag[@]}"} \
    --sign "$identity" "$old"
  codesign --verify --deep --strict "$old"
  python3 -m http.server "$port" --bind 127.0.0.1 --directory "$serve" >"$work/http.log" 2>&1 &
  server=$!
  for _ in $(seq 50); do curl -fsS --noproxy '*' -o /dev/null "$feed_url" 2>/dev/null && break; sleep 0.2; done
  set +e
  # --probe only checks (exit 0: there is an update); it takes no --check-immediately.
  "$cli" "$old" --probe --user-agent-name "Wavi release dry run"
  probe=$?
  "$cli" "$old" --check-immediately --user-agent-name "Wavi release dry run" --verbose 2>&1 |
    grep -v -e '^Downloaded ' -e '^Extracting Update ('
  update=${PIPESTATUS[0]}
  set -e
  echo "  sparkle-cli --probe exit $probe (0: an update is there), install exit $update"
  [ $probe = 0 ] && [ $update = 0 ] || fail "sparkle-cli did not update the old copy"
  [ "$(plist "$old" CFBundleVersion)" = "$build" ] || fail "after the update the copy is build $(plist "$old" CFBundleVersion)"
  codesign --verify --deep --strict "$old" || fail "the updated copy's signature does not verify"
  echo "  the copy is now build $build and its signature verifies; requests: $(grep -c '"GET ' "$work/http.log")"
fi

step "done: $run"
ls -la "$run"
