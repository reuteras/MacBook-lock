#!/usr/bin/env bash
# Build MacBook Lock.app into ./build. Needs macOS 13+ and the Xcode command-line tools.
# The app is for Macs with Apple silicon only (arm64); Intel Macs are not supported.
#   scripts/build-app.sh
# Environment:
#   VERSION=1.2.0            version shown in Finder/About (default: the one in Info.plist)
#   BUILD_NUMBER=42          CFBundleVersion (default: the one in Info.plist)
#   CODESIGN_IDENTITY="Developer ID Application: ..."   sign for distribution (default: ad-hoc)
set -euo pipefail
cd "$(dirname "$0")/.."

build_flags=(-c release --product MacBookLock --arch arm64)
swift build "${build_flags[@]}"
bin_dir="$(swift build "${build_flags[@]}" --show-bin-path)"

archs="$(lipo -archs "$bin_dir/MacBookLock")"
if [[ "$archs" != "arm64" ]]; then
    echo "Expected an arm64-only binary, got: $archs" >&2
    exit 1
fi

app="build/MacBook Lock.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_dir/MacBookLock" "$app/Contents/MacOS/MacBookLock"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"

plist="$app/Contents/Info.plist"
if [[ -n "${VERSION:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$plist"
fi
if [[ -n "${BUILD_NUMBER:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$plist"
fi

# Ad-hoc signature by default: enough to run on your own Mac. A Developer ID signature
# (plus notarization) is needed for other Macs to open it without a Gatekeeper warning.
identity="${CODESIGN_IDENTITY:--}"
sign_flags=(--force --options runtime --sign "$identity")
if [[ "$identity" != "-" ]]; then
    sign_flags+=(--timestamp)
fi
codesign "${sign_flags[@]}" "$app"
codesign --verify --strict --verbose=2 "$app"

echo "Built: $app"
echo "Install: cp -R \"$app\" /Applications/"
