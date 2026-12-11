#!/bin/bash
# Builds Flickerless.app with the Swift compiler from Xcode or the Command Line Tools.
# Usage: ./build.sh            -> build/Flickerless.app
#        ./build.sh install    -> also copies it to /Applications and starts it
#        ./build.sh test       -> builds and runs the unit tests (no camera needed)
set -euo pipefail
cd "$(dirname "$0")"

ARCH=$(uname -m)
TARGET="${ARCH}-apple-macos12.0"
FRAMEWORKS=(-framework IOKit -framework AVFoundation -framework AppKit -framework SwiftUI
            -framework CoreImage -framework CoreVideo -framework ServiceManagement)

if [[ "${1:-}" == "test" ]]; then
  mkdir -p build
  # Everything except the app's entry point, plus the test runner (which has its own main.swift).
  SOURCES=()
  for f in Sources/*.swift; do [[ "$(basename "$f")" == "main.swift" ]] || SOURCES+=("$f"); done
  xcrun swiftc -swift-version 5 -target "$TARGET" "${FRAMEWORKS[@]}" \
    "${SOURCES[@]}" Tests/Unit/*.swift \
    -o build/FlickerlessTests
  build/FlickerlessTests
  exit $?
fi

APP=build/Flickerless.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

xcrun swiftc -O -swift-version 5 -target "$TARGET" "${FRAMEWORKS[@]}" \
  Sources/*.swift \
  -o "$APP/Contents/MacOS/Flickerless"

cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/MenuIcon@2x.png "$APP/Contents/Resources/"
codesign --force --sign - "$APP"
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
  pkill -x Flickerless 2>/dev/null || true
  sleep 1
  rm -rf /Applications/Flickerless.app
  cp -R "$APP" /Applications/
  touch /Applications/Flickerless.app       # refresh the Finder/Dock icon cache
  open /Applications/Flickerless.app
  echo "Installed to /Applications/Flickerless.app"
fi
