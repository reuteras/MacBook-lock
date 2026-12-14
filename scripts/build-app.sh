#!/usr/bin/env bash
# Build MacBook Lock.app into ./build. Needs macOS 13+ and the Xcode command line tools.
#   scripts/build-app.sh            # build for this Mac
#   scripts/build-app.sh universal  # build for Apple silicon and Intel (needs full Xcode)
set -euo pipefail
cd "$(dirname "$0")/.."

arch_flags=()
if [[ "${1:-}" == "universal" ]]; then
    arch_flags=(--arch arm64 --arch x86_64)
fi

swift build -c release --product MacBookLock ${arch_flags[@]+"${arch_flags[@]}"}
bin_dir="$(swift build -c release --product MacBookLock ${arch_flags[@]+"${arch_flags[@]}"} --show-bin-path)"

app="build/MacBook Lock.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_dir/MacBookLock" "$app/Contents/MacOS/MacBookLock"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"

# Ad-hoc signature: enough to run on your own Mac. Use your Developer ID to share it.
codesign --force --options runtime --sign "${CODESIGN_IDENTITY:--}" "$app"

echo "Built: $app"
echo "Install: cp -R \"$app\" /Applications/"
