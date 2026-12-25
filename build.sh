#!/bin/zsh
# Builds "Cat Cursor.app", zips it for download, and installs it in ~/Applications (skip with --no-install).
set -euo pipefail
cd "$(dirname "$0")"
APP="build/Cat Cursor.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/Cat.iconset
SDK="$(xcrun --show-sdk-path)"
# One app for Apple Silicon and Intel, macOS 14 and later.
pids=()
for arch in arm64 x86_64; do
  xcrun swiftc -O -wmo -sdk "$SDK" -target $arch-apple-macos14.0 -o build/CatCursor-$arch Sources/*.swift & pids+=($!)
done
for p in $pids; do wait $p; done
lipo -create build/CatCursor-arm64 build/CatCursor-x86_64 -output "$APP/Contents/MacOS/CatCursor"

for s in 16 32 128 256 512; do
  "$APP/Contents/MacOS/CatCursor" --icon $s build/Cat.iconset/icon_${s}x${s}.png &
  "$APP/Contents/MacOS/CatCursor" --icon $((s*2)) build/Cat.iconset/icon_${s}x${s}@2x.png &
done
wait
iconutil -c icns -o "$APP/Contents/Resources/Cat.icns" build/Cat.iconset

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Cat Cursor</string>
    <key>CFBundleDisplayName</key><string>Cat Cursor</string>
    <key>CFBundleIdentifier</key><string>local.catcursor</string>
    <key>CFBundleExecutable</key><string>CatCursor</string>
    <key>CFBundleIconFile</key><string>Cat</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.2</string>
    <key>CFBundleVersion</key><string>3</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
cp -R Sounds "$APP/Contents/Resources/"
codesign --force --deep --sign - -r='designated => identifier "local.catcursor"' "$APP"
ditto -c -k --keepParent "$APP" build/Cat-Cursor.zip
[[ "${1:-}" == "--no-install" ]] && { echo "Built: build/Cat-Cursor.zip"; exit 0; }
mkdir -p ~/Applications
pkill -x CatCursor 2>/dev/null || true
rm -rf ~/Applications/"Cat Cursor.app"
cp -R "$APP" ~/Applications/
echo "Installed: ~/Applications/Cat Cursor.app"
