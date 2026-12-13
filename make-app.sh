#!/bin/sh
# Build lide.app, install it to /Applications and a `lide` command to ~/.local/bin.
# --dist: universal (Apple silicon + Intel) build for a release, not installed. LIDE_VERSION sets the version.
set -e
cd "$(dirname "$0")"
VERSION="${LIDE_VERSION:-0.1}"
if [ "$1" = "--dist" ]; then
  swift build -c release --arch arm64 --arch x86_64
  BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/lide"
else
  swift build -c release
  BIN=.build/release/lide
fi
APP=build/lide.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/lide"
mkdir -p "$APP/Contents/Resources"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>lide</string>
  <key>CFBundleIdentifier</key><string>local.lide</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleName</key><string>lide</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <!-- Alternate: lide shows in Open With and takes Dock drops, but never becomes the default by itself -->
  <key>CFBundleDocumentTypes</key><array>
    <dict>
      <key>CFBundleTypeName</key><string>Folder</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.folder</string></array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Text</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.text</string><string>public.source-code</string><string>public.script</string></array>
    </dict>
    <dict>
      <!-- no system type, or the wrong one (.ts is MPEG-2 video): match by extension -->
      <key>CFBundleTypeName</key><string>Source Code</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>CFBundleTypeExtensions</key><array>
        <string>go</string><string>mod</string><string>sum</string><string>rs</string><string>ts</string><string>mts</string><string>cts</string>
        <string>jsx</string><string>cjs</string><string>jsonc</string><string>lock</string><string>env</string>
      </array>
    </dict>
  </array>
</dict></plist>
EOF
codesign --force --options runtime --sign - "$APP"
echo "built $APP"
[ "$1" = "--dist" ] && exit 0

rm -rf /Applications/lide.app
ditto "$APP" /Applications/lide.app
# refresh Open With now, not at the next Finder scan
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -f /Applications/lide.app
"$LSREGISTER" -u "$APP" 2>/dev/null || true # the build copy would show up twice in Open With
mkdir -p ~/.local/bin
cat > ~/.local/bin/lide <<'EOF2'
#!/bin/sh
# lide [folder | file …]: open in lide.app (a running lide takes them as new tabs or a new folder)
exec open -a /Applications/lide.app "$@"
EOF2
chmod +x ~/.local/bin/lide
echo "installed /Applications/lide.app and ~/.local/bin/lide"
