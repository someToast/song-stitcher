#!/bin/zsh
# Builds Song Stitcher for release: universal, signed with Developer ID and
# the hardened runtime, notarized, stapled, and zipped as
# dist/Song-Stitcher-<version>.zip, ready to attach to a GitHub release.
#
# Needs, once on this Mac:
#   - Xcode and xcodegen
#   - a "Developer ID Application" certificate in the login keychain
#   - notary credentials saved with:
#       xcrun notarytool store-credentials <profile> --apple-id <Apple ID> --team-id <Team ID>
# Usage: NOTARY_PROFILE=<profile> ./release.sh
set -eo pipefail
cd "${0:A:h}"
profile="${NOTARY_PROFILE:?Set NOTARY_PROFILE to the name of your saved notary credentials}"
ident=$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/{print $2; exit}')
[[ -n "$ident" ]] || { echo "No Developer ID Application certificate in the keychain."; exit 1; }
team=$(echo "$ident" | sed -E 's/.*\(([A-Z0-9]+)\)$/\1/')
xcrun notarytool history --keychain-profile "$profile" >/dev/null 2>&1 \
    || { echo "No notary credentials saved as \"$profile\" (see the top of this script)."; exit 1; }

(cd App && xcodegen generate)
# Its own build folder, so a copy of the debug build can keep running.
xcodebuild -project App/SongStitcher.xcodeproj -scheme SongStitcher -configuration Release \
    -derivedDataPath App/build-release -destination "generic/platform=macOS" \
    ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$ident" DEVELOPMENT_TEAM="$team" \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS=--timestamp \
    clean build | grep -E "error:|warning: |BUILD" || true

app="App/build-release/Build/Products/Release/Song Stitcher.app"
codesign --verify --deep --strict --verbose=2 "$app"
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")
mkdir -p dist
zip="dist/Song-Stitcher-${version}.zip"
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"
echo "Submitting to Apple for notarization (usually a few minutes)…"
xcrun notarytool submit "$zip" --keychain-profile "$profile" --wait
xcrun stapler staple "$app"
spctl --assess --type execute --verbose=2 "$app"
# Zip again, so the download carries the stapled ticket.
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"
echo "ready: $zip"
