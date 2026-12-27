#!/bin/bash
# Builds "Dipstick.app" (universal arm64 + x86_64, macOS 13+, ad-hoc signed).
#   ./build.sh            build into macos/build/
#   ./build.sh install    also copy to /Applications (needed for Open at login)
set -euo pipefail
cd "$(dirname "$0")"
NAME="Dipstick"
APP="build/$NAME.app"
VERSION="1.0"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj

for arch in arm64 x86_64; do
  xcrun swiftc -O -swift-version 5 -target "$arch-apple-macos13.0" \
    -sdk "$(xcrun --show-sdk-path --sdk macosx)" \
    -o "build/obj/Dipstick-$arch" Dipstick.swift
done
lipo -create build/obj/Dipstick-arm64 build/obj/Dipstick-x86_64 -output "$APP/Contents/MacOS/Dipstick"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleExecutable</key><string>Dipstick</string>
  <key>CFBundleIdentifier</key><string>io.github.dipstick</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST

xattr -cr "$APP"
codesign --force --sign - --timestamp=none "$APP"
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
  pkill -x Dipstick 2>/dev/null || true
  rm -rf "/Applications/$NAME.app"
  cp -R "$APP" /Applications/
  echo "Installed /Applications/$NAME.app"
fi
