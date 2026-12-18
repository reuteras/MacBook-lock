#!/usr/bin/env bash
# Build MacBook Lock.app into ./build. Needs macOS 14+ and Xcode 16 or later (Swift 6).
# The app is for Macs with Apple silicon only (arm64); Intel Macs are not supported.
#   scripts/build-app.sh
# Environment:
#   VERSION=1.2.0            version shown in the menu and Finder (default: the newest v* git tag,
#                            so a local build matches the release it is based on; without git or
#                            tags, the 0.0.0 placeholder in Resources/Info.plist)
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
# The version lives in the git tags (the Release workflow creates them), not in Info.plist.
if [[ -z "${VERSION:-}" ]] && tag="$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null)"; then
    VERSION="${tag#v}"
    if ! git describe --tags --exact-match --match "$tag" >/dev/null 2>&1; then
        echo "Note: building $(git rev-parse --short HEAD), which has commits after $tag; it is labelled $VERSION."
    fi
fi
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
team="$(codesign -dv "$app" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
if [[ "$identity" == "-" ]]; then
    echo "Signed: ad-hoc"
else
    echo "Signed: $identity (team ${team:-unknown})"
fi

built_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
built_number="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")"
echo "Built: $app ($built_version build $built_number)"
echo "Install: cp -R \"$app\" /Applications/"
