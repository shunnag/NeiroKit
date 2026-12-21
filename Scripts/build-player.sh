#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
release=$(Scripts/bundle-version.sh)
build=$(Scripts/bundle-version.sh --build)
swift build -c release --product NeiroPlayer
bin=$(swift build -c release --show-bin-path)
app="$PWD/.build/NeiroPlayer.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp LICENSE "$app/Contents/Resources/LICENSE"
# Include the statically linked engine and the player's own preference store.
manifest="$app/Contents/Resources/PrivacyInfo.xcprivacy"
cp Sources/NeiroEngine/PrivacyInfo.xcprivacy "$manifest"
plutil -insert NSPrivacyAccessedAPITypes -json '{
    "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
    "NSPrivacyAccessedAPITypeReasons": ["CA92.1"]
}' -append "$manifest"
plutil -lint "$manifest"
cp "$bin/NeiroPlayer" "$app/Contents/MacOS/NeiroPlayer"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>io.github.shunnag.NeiroPlayer</string>
    <key>CFBundleName</key><string>NeiroPlayer</string>
    <key>CFBundleExecutable</key><string>NeiroPlayer</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>$build</string>
    <key>CFBundleShortVersionString</key><string>$release</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>CFBundleDocumentTypes</key><array>
        <dict>
            <key>CFBundleTypeName</key><string>MIDI and SoundFont files</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>CFBundleTypeExtensions</key><array><string>mid</string><string>midi</string><string>sf2</string></array>
        </dict>
    </array>
</dict></plist>
PLIST
plutil -lint "$app/Contents/Info.plist"
test "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" = "$build"
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$release"
codesign --force --sign - "$app"
printf '%s\n' "$app"
