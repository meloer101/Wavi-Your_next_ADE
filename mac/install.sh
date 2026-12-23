#!/bin/bash
# Builds the native app in Release and installs it as "/Applications/Wavi Preview.app" (`npm run app:install:mac`;
# the app's `wavi` CLI is its own WaviCli, so no `out/` is needed), next to the Electron Wavi.app until the switch
# (PRD §6.21). Signed with the keychain's Developer ID Application identity (ad hoc when there is none); not notarized and without the update key, so it is for this Mac only and does not update itself
# (mac/release.sh makes the release). The copy it replaces goes to the Trash. A running Wavi Preview keeps its old
# code until it is quit and opened again.
set -euo pipefail
cd "$(dirname "$0")"

identity=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)
sign=(CODE_SIGN_STYLE=Manual ENABLE_HARDENED_RUNTIME=YES "CODE_SIGN_IDENTITY=${identity:--}")
# No update key, so this build never updates itself.

xcodegen --quiet
xcodebuild build -quiet -project WaviMac.xcodeproj -scheme WaviMac -configuration Release \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath DerivedData "${sign[@]}" WAVI_SPARKLE_PUBLIC_KEY=
built=DerivedData/Build/Products/Release/WaviMac.app
codesign --verify --deep --strict "$built"

target="/Applications/Wavi Preview.app"
staged="/Applications/.Wavi Preview.app.installing"
rm -rf "$staged"
ditto "$built" "$staged"
if [ -e "$target" ]; then
  trashed="$HOME/.Trash/Wavi Preview $(date +%Y-%m-%d\ %H.%M.%S).app"
  mv "$target" "$trashed"
  echo "previous app: $trashed"
fi
mv "$staged" "$target"
echo "installed $target ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$target/Contents/Info.plist"), signed: ${identity:-ad hoc})"
if pgrep -f "^$target/Contents/MacOS/WaviMac$" >/dev/null; then echo "Wavi Preview is running: quit it and open it again for the new build."; fi
