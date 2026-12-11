#!/bin/sh
# Build lide.app so it can live in /Applications and launch from Dock/Spotlight.
set -e
cd "$(dirname "$0")"
swift build -c release
APP=build/lide.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/lide "$APP/Contents/MacOS/lide"
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>lide</string>
  <key>CFBundleIdentifier</key><string>local.lide</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleName</key><string>lide</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
EOF
codesign --force --options runtime --sign - "$APP"
echo "built $APP"
