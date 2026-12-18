#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
build=$(mktemp -d "${TMPDIR:-/tmp}/LaunchNow-tests.XXXXXXXX")
trap 'rm -rf "$build"' EXIT
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$build/modules}"
set -- -swift-version 5 -target "$(uname -m)-apple-macosx15.0" \
    LaunchNow/AppInfo.swift LaunchNow/LocalizedAppName.swift LaunchNow/FolderInfo.swift LaunchNow/GridLayout.swift \
    LaunchNow/GridDragHover.swift LaunchNow/Animations.swift
xcrun swiftc "$@" LaunchNow/GeometryUtils.swift Tests/GridLayoutTests.swift Tests/MoveMatrix.swift -o "$build/LayoutTests"
"$build/LayoutTests"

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
