#!/bin/zsh
# Builds Mousify.app next to this script. Usage: ./build.sh [--install]   (--install copies it to ~/Applications)
set -e
cd "$(dirname "$0")"
APP=build/Mousify.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if ! out=$(swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14" Sources/*.swift -o "$APP/Contents/MacOS/Mousify" 2>&1); then
  echo "$out" | grep -v "warning:"; echo "BUILD FAILED"; exit 1
fi
test -x "$APP/Contents/MacOS/Mousify"
cp Info.plist "$APP/Contents/Info.plist"
cp assets/Mousify.icns "$APP/Contents/Resources/Mousify.icns"
cp -R assets/ar.lproj "$APP/Contents/Resources/"          # what macOS says when it asks for a permission, in Arabic
# Sign with a stable identity so macOS keeps the Accessibility/Microphone permissions across rebuilds.
ID=$(security find-identity -p codesigning -v | grep -m1 "Apple Development" | awk '{print $2}')
codesign --force --sign "${ID:--}" --identifier io.github.alhamou.mousify "$APP" >/dev/null 2>&1
echo "built $APP (signed: ${ID:-adhoc})"
if [[ "$1" == "--install" ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/Mousify.app && cp -R "$APP" ~/Applications/ && echo "installed ~/Applications/Mousify.app"
fi
