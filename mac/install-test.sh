#!/bin/bash
# Builds main in Release (Developer ID) and installs it as "~/Applications/Wavi Native Test.app", the author's daily
# test build (CLAUDE.md): run it after each merge into main. It builds in a worktree and a DerivedData of its own under
# ~/Library/Caches/wavi-test-build, so a rebuild is incremental and never shares a build database with a session's
# checks (a shared one is locked while another build runs). While the app is running, a detached waiter swaps the build
# in once the author quits it and opens it again; a newer run replaces an older waiter. Log: wavi-test-build/log.
set -euo pipefail
self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
root="$HOME/Library/Caches/wavi-test-build"
target="$HOME/Applications/Wavi Native Test.app"
staged="$root/WaviMac.app"
running() { pgrep -f "^$target/Contents/MacOS/WaviMac$" >/dev/null; }

# The waiter (run from the copy in $root, so an edit of this file in a checkout never reaches a running bash).
if [ "${1:-}" = --swap ]; then
  reopen=$2
  while running; do sleep 2; done
  tmp="$HOME/Applications/.Wavi Native Test.app.installing"
  rm -rf "$tmp"
  ditto "$staged" "$tmp"
  if [ -e "$target" ]; then mv "$target" "$HOME/.Trash/Wavi Native Test $(date +%Y-%m-%d\ %H.%M.%S).app"; fi
  mv "$tmp" "$target"
  cp "$root/built" "$root/installed"
  rm -f "$root/waiter.pid"
  echo "$(date) installed $(cat "$root/installed")"
  if [ "$reopen" = 1 ]; then open "$target"; fi
  exit 0
fi

mkdir -p "$root"
until mkdir "$root/lock" 2>/dev/null; do
  echo "another test build is running (remove $root/lock if none is): waiting"
  sleep 10
done
trap 'rmdir "$root/lock"' EXIT

git_dir=$(git -C "$(dirname "$self")" rev-parse --path-format=absolute --git-common-dir)
src="$root/src"
[ -d "$src" ] || git --git-dir="$git_dir" worktree add -q --detach "$src" main
git -C "$src" checkout -q --detach main
commit=$(git -C "$src" rev-parse --short HEAD)
if [ "$(cat "$root/installed" 2>/dev/null)" = "$commit" ]; then
  echo "Wavi Native Test is already main $commit"
  exit 0
fi

cd "$src/mac"
./fetch-vendor.sh
identity=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)
xcodegen --quiet
# No update key: with it Sparkle would replace this build with the published Wavi Preview (same bundle id and feed).
start=$(date +%s)
xcodebuild build -quiet -project WaviMac.xcodeproj -scheme WaviMac -configuration Release \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$root/DerivedData" \
  CODE_SIGN_STYLE=Manual ENABLE_HARDENED_RUNTIME=YES "CODE_SIGN_IDENTITY=${identity:--}" WAVI_SPARKLE_PUBLIC_KEY=
built="$root/DerivedData/Build/Products/Release/WaviMac.app"
codesign --verify --deep --strict "$built"
echo "built main $commit in $(($(date +%s) - start)) s" | tee -a "$root/log"

# A waiter of an older build goes before its app is replaced.
if [ -f "$root/waiter.pid" ]; then kill "$(cat "$root/waiter.pid")" 2>/dev/null || true; fi
rm -rf "$staged"
ditto "$built" "$staged"
echo "$commit" >"$root/built"
cp "$self" "$root/install-test.sh"
if running; then
  (nohup /bin/bash "$root/install-test.sh" --swap 1 >>"$root/log" 2>&1 & echo $! >"$root/waiter.pid")
  echo "Wavi Native Test is running: main $commit goes in when it is quit, and it opens again"
else
  /bin/bash "$root/install-test.sh" --swap 0 | tee -a "$root/log"
fi
