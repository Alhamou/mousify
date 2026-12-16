#!/bin/zsh
# Builds a signed, notarized Mousify DMG for a GitHub release.
# Usage: ./release.sh 1.0.0
# Needs a "Developer ID Application" identity and a notarytool profile stored once with:
#   xcrun notarytool store-credentials <profile> --apple-id <Apple ID> --team-id <TEAM>
# Set TEAM_ID / NOTARY_PROFILE to use your own (defaults are the maintainer's).
set -e
cd "$(dirname "$0")"
VERSION=${1:?usage: ./release.sh <version>}
TEAM_ID=${TEAM_ID:-9YQSNGHYX6}
PROFILE=${NOTARY_PROFILE:-nadhif-notary}
ID=$(security find-identity -v -p codesigning | grep -F "Developer ID Application" | grep -F "($TEAM_ID)" | awk '{print $2}' | head -1)
[[ -n "$ID" ]] || { echo "no Developer ID Application identity for team $TEAM_ID"; exit 1; }

./build.sh >/dev/null
APP=build/Mousify.app
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
codesign --force --options runtime --timestamp --entitlements entitlements.plist --sign "$ID" "$APP"
codesign --verify --strict "$APP"

notarize() {
  local out id st
  out=$(xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json) || true
  id=$(echo "$out" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))' 2>/dev/null)
  st=$(echo "$out" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))' 2>/dev/null)
  [[ "$st" == "Accepted" ]] || { echo "notarization failed: xcrun notarytool log $id --keychain-profile $PROFILE"; exit 1; }
}

WORK=$(mktemp -d)
ditto -c -k --keepParent "$APP" "$WORK/app.zip"
echo "notarizing the app…"; notarize "$WORK/app.zip"
xcrun stapler staple -q "$APP"

mkdir -p "$WORK/stage" dist
cp -R "$APP" "$WORK/stage/"
ln -s /Applications "$WORK/stage/Applications"
DMG=dist/Mousify-$VERSION.dmg
rm -f "$DMG"
hdiutil create -volname "Mousify $VERSION" -srcfolder "$WORK/stage" -ov -format UDZO -quiet "$DMG"
codesign --force --timestamp --sign "$ID" "$DMG"
echo "notarizing the DMG…"; notarize "$DMG"
xcrun stapler staple -q "$DMG"
spctl -a -t open --context context:primary-signature "$DMG" && echo "Gatekeeper: accepted"
rm -rf "$WORK"
echo "$DMG"
