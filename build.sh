#!/bin/zsh
# Builds LogiSwitch.app (Apple Silicon + Intel) into ./build
set -euo pipefail
cd "$(dirname "$0")"

APP=build/LogiSwitch.app
rm -rf build && mkdir -p "$APP/Contents/MacOS"

for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$arch-apple-macos13" \
    Sources/main.swift -o "build/LogiSwitch-$arch"
done
lipo -create build/LogiSwitch-arm64 build/LogiSwitch-x86_64 -output "$APP/Contents/MacOS/LogiSwitch"
rm build/LogiSwitch-arm64 build/LogiSwitch-x86_64

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.logiswitch</string>
  <key>CFBundleName</key><string>LogiSwitch</string>
  <key>CFBundleExecutable</key><string>LogiSwitch</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>LogiSwitch tells your other Mac when your mouse or keyboard switches, so the other one can follow. Local network only, nothing goes to the internet.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $PWD/$APP"
