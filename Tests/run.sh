#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
build=$(mktemp -d "${TMPDIR:-/tmp}/LaunchNow-tests.XXXXXXXX")
trap 'rm -rf "$build"' EXIT
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$build/modules}"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx15.0" \
    LaunchNow/LocalizedAppName.swift Tests/LocalizedAppNameTests.swift -o "$build/LocalizedAppNameTests"
"$build/LocalizedAppNameTests"
set -- -swift-version 5 -target "$(uname -m)-apple-macosx15.0" \
    LaunchNow/AppInfo.swift LaunchNow/LocalizedAppName.swift LaunchNow/InterfaceText.swift LaunchNow/FolderInfo.swift LaunchNow/GridLayout.swift \
    LaunchNow/GridDragHover.swift LaunchNow/Animations.swift
xcrun swiftc "$@" LaunchNow/GeometryUtils.swift Tests/GridLayoutTests.swift Tests/MoveMatrix.swift -o "$build/LayoutTests"
"$build/LayoutTests"

# Run in a disposable bundle to exercise Foundation lookup, including InfoPlist.strings.
testapp="$build/InterfaceTests.app/Contents"
mkdir -p "$testapp/MacOS" "$testapp/Resources"
cp -R zh-Hans.lproj en.lproj "$testapp/Resources/"
cat > "$testapp/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>InterfaceTests</string>
    <key>CFBundleIdentifier</key><string>example.local.InterfaceTests</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleName</key><string>Test</string>
    <key>CFBundleDisplayName</key><string>Test</string>
    <key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx15.0" \
    LaunchNow/InterfaceText.swift LaunchNow/LocalizedAppName.swift LaunchNow/AppInfo.swift \
    Tests/ChineseInterfaceTests.swift -o "$testapp/MacOS/InterfaceTests"
"$testapp/MacOS/InterfaceTests" -AppleLanguages '(zh-Hans-CN)'

# Use the native SwiftData runtime even on CLT-only Macs without SwiftDataMacros.
models=LaunchNow/PersistenceModels.swift
if ! xcodebuild -version >/dev/null 2>&1; then
    python3 Tests/PreviewSupport/expand_models.py "$models" > "$build/PersistenceModels.swift"
    models="$build/PersistenceModels.swift"
fi
xcrun swiftc "$@" LaunchNow/AppCacheManager.swift LaunchNow/AppStore.swift \
    "$models" Tests/StoreRoundTrip.swift -o "$build/StoreTests"
"$build/StoreTests"

xcrun swiftc "$@" "$models" Tests/StorageTests.swift -o "$build/StorageTests"
"$build/StorageTests"
