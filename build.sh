#!/bin/zsh
# Builds Sawt.app next to this script. Usage: ./build.sh [--install]   (--install copies it to ~/Applications)
set -e
cd "$(dirname "$0")"
APP=build/Sawt.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if ! out=$(swiftc -O -swift-version 5 -target arm64-apple-macos14 Sources/*.swift -o "$APP/Contents/MacOS/Sawt" 2>&1); then
  echo "$out" | grep -v "warning:"; echo "BUILD FAILED"; exit 1
fi
test -x "$APP/Contents/MacOS/Sawt"
cp Info.plist "$APP/Contents/Info.plist"
cp assets/Sawt.icns "$APP/Contents/Resources/Sawt.icns"
# Sign with a stable identity so macOS keeps the Accessibility/Microphone permissions across rebuilds.
ID=$(security find-identity -p codesigning -v | grep -m1 "Apple Development" | awk '{print $2}')
codesign --force --sign "${ID:--}" --identifier local.sawt.app "$APP" >/dev/null 2>&1
echo "built $APP (signed: ${ID:-adhoc})"
if [[ "$1" == "--install" ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/Sawt.app && cp -R "$APP" ~/Applications/ && echo "installed ~/Applications/Sawt.app"
fi
