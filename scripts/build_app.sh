#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Macrain"
APP_BUNDLE="$ROOT_DIR/$APP_NAME.app"
BUILD_BIN="$ROOT_DIR/.build/release/$APP_NAME"

echo "Building $APP_NAME (release)..."
cd "$ROOT_DIR"
CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache \
SWIFT_MODULE_CACHE_PATH=/tmp/swift-module-cache \
swift build -c release --disable-sandbox --cache-path /tmp/swiftpm-cache --product "$APP_NAME"

echo "Packaging $APP_BUNDLE..."
rm -rf "$ROOT_DIR/RainMac.app"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BUILD_BIN" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

echo "Generating Macrain AppIcon.icns..."
CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache \
SWIFT_MODULE_CACHE_PATH=/tmp/swift-module-cache \
swift "$ROOT_DIR/scripts/generate_icon.swift" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Macrain</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.macrain.desktop</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Macrain</string>
    <key>CFBundleDisplayName</key>
    <string>Macrain</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.1.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>Macrain uses Apple Events to read and control Apple Music, Spotify, and system volume for widgets.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Macrain optionally uses audio input to drive real-time FFT spectrum visualizers (AudioLevel skins).</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Rainmeter Skin Package</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>rmskin</string>
            </array>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Owner</string>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Macrain Portable Widget Package</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>macskin</string>
            </array>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Owner</string>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.macrain.macskin</string>
            <key>UTTypeDescription</key>
            <string>Macrain Portable Widget Package</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.zip-archive</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>macskin</string>
                </array>
            </dict>
        </dict>
    </array>
</dict>
</plist>
EOF

echo "Done! Launch with: open \"$APP_BUNDLE\""
