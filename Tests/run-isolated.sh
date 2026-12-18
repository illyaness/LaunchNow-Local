#!/bin/sh
# Build a separate app with independent preferences and a temporary layout store.
set -eu
cd "$(dirname "$0")/.."
build=$(mktemp -d "${TMPDIR:-/tmp}/LaunchNow-preview.XXXXXXXX")
bundle_id=Kevin.LaunchNow.DragTest
xcodebuild -project LaunchNow.xcodeproj -scheme LaunchNow -configuration Debug \
    -derivedDataPath "$build" PRODUCT_BUNDLE_IDENTIFIER="$bundle_id" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build
app="$build/Build/Products/Debug/LaunchNow Local.app"
actual=$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
if [ "$actual" != "$bundle_id" ]; then
    echo "Unexpected bundle identifier. Refusing to open the app." >&2
    exit 1
fi
echo "Running $app"
exec "$app/Contents/MacOS/LaunchNow Local"
