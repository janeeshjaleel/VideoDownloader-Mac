#!/bin/bash
# Builds "dist/Video Downloader.app" (Apple silicon + Intel), then VideoDownloader-Mac.dmg (drag to Applications)
# and VideoDownloader-Mac.zip. Needs a Mac with Xcode's command line tools.
set -euo pipefail
cd "$(dirname "$0")"
VERSION="${VERSION:-1.0}"
BUILD="${BUILD:-1}"
APP="dist/Video Downloader.app"

rm -rf dist build
mkdir -p build "$APP/Contents/MacOS" "$APP/Contents/Resources/app"
for arch in arm64 x86_64; do
  swiftc -O -parse-as-library -target "$arch-apple-macos12" Sources/VideoDownloaderApp.swift -o "build/VideoDownloader-$arch"
done
lipo -create build/VideoDownloader-arm64 build/VideoDownloader-x86_64 -output "$APP/Contents/MacOS/VideoDownloader"

sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"
cp app/server.py app/index.html app/requirements.lock app/start.sh "$APP/Contents/Resources/app/"
chmod 755 "$APP/Contents/Resources/app/start.sh"
cp -R extension "$APP/Contents/Resources/extension"

ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z $d $d Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Safari extension: a small app extension inside the app (Contents/PlugIns) holding the same
# popup script as the Chrome one, plus a helper that hands the page address to the app.
APPEX="$APP/Contents/PlugIns/Video Downloader Safari.appex"
mkdir -p "$APPEX/Contents/MacOS" "$APPEX/Contents/Resources"
for arch in arm64 x86_64; do
  swiftc -O -parse-as-library -application-extension -module-name VideoDownloaderSafari \
    -target "$arch-apple-macos12" safari/SafariWebExtensionHandler.swift \
    -Xlinker -e -Xlinker _NSExtensionMain -framework SafariServices -o "build/safari-$arch"
done
lipo -create build/safari-arm64 build/safari-x86_64 -output "$APPEX/Contents/MacOS/VideoDownloaderSafari"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" safari/Info.plist > "$APPEX/Contents/Info.plist"
plutil -lint "$APPEX/Contents/Info.plist"
cp safari/manifest.json safari/background.js extension/offer.js "$APPEX/Contents/Resources/"
cp -R extension/icons "$APPEX/Contents/Resources/icons"
# App extensions must run in Apple's sandbox.
codesign --force --options runtime --timestamp=none --entitlements safari/extension.entitlements --sign - "$APPEX"

# Ad-hoc signature with the hardened runtime. (A Developer ID signature + notarization would remove
# macOS's "Open Anyway" step; see README.md.) Not --deep, so the extension keeps its own sandbox signature.
codesign --force --options runtime --timestamp=none --sign - "$APP"
codesign --verify --strict --verbose=2 "$APP"
lipo -info "$APP/Contents/MacOS/VideoDownloader"

# The uninstaller: a small app that moves Video Downloader and its setup files to the Trash
UNI="dist/Uninstall Video Downloader.app"
osacompile -o "$UNI" uninstaller/Uninstall.applescript
cp uninstaller/uninstall.sh "$UNI/Contents/Resources/uninstall.sh"
chmod 755 "$UNI/Contents/Resources/uninstall.sh"
cp "$APP/Contents/Resources/AppIcon.icns" "$UNI/Contents/Resources/applet.icns"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.janeeshjaleel.videodownloader.uninstaller" "$UNI/Contents/Info.plist" 2>/dev/null \
  || /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string com.janeeshjaleel.videodownloader.uninstaller" "$UNI/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :NSHumanReadableCopyright string © 2026 Janeesh Jaleel" "$UNI/Contents/Info.plist" 2>/dev/null || true
codesign --force --deep --options runtime --timestamp=none --sign - "$UNI"
codesign --verify --strict --verbose=2 "$UNI"

cd dist
if [ "${SKIP_DMG:-0}" = "1" ]; then ls -la; exit 0; fi
ditto -c -k --sequesterRsrc --keepParent "Video Downloader.app" VideoDownloader-Mac.zip
mkdir -p dmg
cp -R "Video Downloader.app" dmg/
cp -R "Uninstall Video Downloader.app" dmg/
cp "../installer/Install Video Downloader.command" dmg/
chmod 755 "dmg/Install Video Downloader.command"
ln -s /Applications dmg/Applications
# python.org's official Python installer, when the build fetched one (PYTHON_PKG_DIR)
if [ -n "${PYTHON_PKG_DIR:-}" ]; then cp "$PYTHON_PKG_DIR"/*.pkg dmg/; fi
hdiutil create -volname "Video Downloader" -srcfolder dmg -ov -format UDZO VideoDownloader-Mac.dmg
rm -rf dmg
shasum -a 256 VideoDownloader-Mac.dmg VideoDownloader-Mac.zip | tee SHA256SUMS.txt
ls -la
