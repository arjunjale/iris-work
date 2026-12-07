#!/bin/bash
# Build Iris.app (work edition) from this package.
#   ./build.sh                         build into .build/Iris.app (+ .build/iris-ctl), ad-hoc signed
#   ./build.sh --sign "Developer ID Application: …"   sign with that identity instead (hardened runtime)
#   ./build.sh --out DIR [--build-number N]
#   ./build.sh --install               also copy it to /Applications and launch it (quits a running copy)
#
# Signing: ad hoc by default ("-"), hardened runtime on, Iris.entitlements (Apple Events only).
# An ad-hoc app runs on the Mac that built it; macOS asks again for Accessibility / Screen
# Recording after every rebuild (the signature changes). For a build that keeps its grants and
# runs on other Macs: a Developer ID identity, then notarize and staple — see docs/PLAN.md §7.
set -euo pipefail
OUT="" INSTALL=no BUILD_NUMBER="" IDENTITY="-"
while [ $# -gt 0 ]; do
  case "$1" in
    --install) INSTALL=yes ;;
    --out) OUT=${2:?--out needs a directory}; shift ;;
    --build-number) BUILD_NUMBER=${2:?--build-number needs a number}; shift ;;
    --sign) IDENTITY=${2:?--sign needs an identity}; shift ;;
    *) echo "usage: build.sh [--install] [--out DIR] [--build-number N] [--sign IDENTITY]" >&2; exit 2 ;;
  esac
  shift
done
if [ -n "$OUT" ]; then mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd); fi
cd "$(dirname "$0")"
OUT=${OUT:-$PWD/.build}
swift build -c release --arch arm64 2>&1 | grep -E "error:|Build complete" | tail -5
BIN="$(swift build -c release --arch arm64 --show-bin-path)"
[ -x "$BIN/Iris" ] || { echo "build failed" >&2; exit 1; }
APP="$OUT/Iris.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp "$BIN/Iris" "$APP/Contents/MacOS/Iris"
cp Info.plist "$APP/Contents/Info.plist"
[ -z "$BUILD_NUMBER" ] || /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :IrisCommit string $(git rev-parse --short HEAD 2>/dev/null || echo unknown)" "$APP/Contents/Info.plist"  # Settings › About
for b in "$BIN"/*.bundle; do [ -e "$b" ] && { mkdir -p "$APP/Contents/Resources"; cp -R "$b" "$APP/Contents/Resources/"; }; done

codesign --force --options runtime --entitlements Iris.entitlements --sign "$IDENTITY" "$APP" >/dev/null
codesign --verify --strict "$APP"
echo "built $APP (signed: $([ "$IDENTITY" = "-" ] && echo "ad hoc" || echo "$IDENTITY"))"
swiftc -O iris-ctl.swift -o "$OUT/iris-ctl" 2>/dev/null && echo "built $OUT/iris-ctl"

if [ "$INSTALL" = yes ]; then
  pkill -x Iris 2>/dev/null && sleep 0.5 || true
  rm -rf /Applications/Iris.app.previous
  [ -d /Applications/Iris.app ] && mv /Applications/Iris.app /Applications/Iris.app.previous
  ditto "$APP" /Applications/Iris.app
  open -a /Applications/Iris.app
  echo "installed /Applications/Iris.app and launched it"
fi
