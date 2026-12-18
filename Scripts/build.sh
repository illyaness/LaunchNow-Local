#!/bin/bash
# Build from the repository root using the existing macOS Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."
output=${1:-"$PWD/dist"}
mkdir -p "$output"
name='LaunchNow Local'
bundle_id='io.github.illyaness.LaunchNowLocal'
version='1.9.3'
if [[ ${2:-} == --preview ]]; then
    name='LaunchNow Local Preview'
    bundle_id='Kevin.LaunchNow.DragTest'
fi
archive="$output/${name// /-}-$version-arm64.dmg"
if [[ -e "$output/$name.app" || -e "$archive" ]]; then
    echo "Output already exists. Choose an empty directory." >&2
    exit 1
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/LaunchNow-Build.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/$name.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources"
python3 Tests/PreviewSupport/expand_models.py LaunchNow/PersistenceModels.swift > "$work/PersistenceModels.swift"
sources=()
for path in LaunchNow/*.swift; do
    [[ "$path" != "LaunchNow/PersistenceModels.swift" ]] && sources+=("$path")
done
xcrun swiftc -swift-version 5 -module-name LaunchNow -O -target arm64-apple-macosx15.0 \
    -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$work/modules}" \
    -D LAUNCHNOW_STANDALONE "${sources[@]}" "$work/PersistenceModels.swift" \
    Tests/PreviewSupport/PreviewUI.swift -o "$app/Contents/MacOS/$name"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>$name</string>
    <key>CFBundleName</key><string>$name</string>
    <key>CFBundleExecutable</key><string>$name</string>
    <key>CFBundleIdentifier</key><string>$bundle_id</string>
    <key>CFBundleIconFile</key><string>LaunchNow.icns</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>20261218</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
for folder in *.lproj; do
    mkdir -p "$resources/$folder"
    cp "$folder/Localizable.strings" "$resources/$folder/"
done
cp LICENSE NOTICE.md "$resources/"
if [[ -n "${PREBUILT_ICON:-}" ]]; then
    cp "$PREBUILT_ICON" "$resources/LaunchNow.icns"
else
    mkdir -p "$work/LaunchNow.iconset"
    for size in 16 32 128 256 512; do
        for scale in 1 2; do
            suffix=''
            if [[ "$scale" == 2 ]]; then suffix='@2x'; fi
            sips --resampleHeightWidth "$((size * scale))" "$((size * scale))" \
                LaunchNow/AppIcon.icon/Assets/*.png \
                --out "$work/LaunchNow.iconset/icon_${size}x${size}${suffix}.png" >/dev/null
        done
    done
    iconutil --convert icns "$work/LaunchNow.iconset" --output "$resources/LaunchNow.icns"
fi
codesign --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
mkdir "$work/image"
ditto "$app" "$work/image/$name.app"
ln -s /Applications "$work/image/Applications"
hdiutil create -quiet -fs HFS+ -format UDZO -volname "$name $version" -srcfolder "$work/image" "$archive"
hdiutil verify -quiet "$archive"
ditto "$app" "$output/$name.app"
codesign --verify --deep --strict "$output/$name.app"
echo "$archive"
