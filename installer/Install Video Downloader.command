#!/bin/bash
# Install Video Downloader (by Janeesh Jaleel).
# Copies the app from this disk image to Applications, checks that its signature is intact,
# then clears macOS's "downloaded from the internet" flag on it, so the app opens without the
# Open Anyway step. If this Mac has no Python 3.10 or newer, it opens python.org's installer
# from the same disk image.
set -u
SRC="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Video Downloader.app"
BUNDLE_ID="com.janeeshjaleel.videodownloader"

fail() { echo ""; echo "Not installed: $1"; echo ""; read -n 1 -s -r -p "Press any key to close..." 2>/dev/null; exit 1; }

[ -d "$SRC/$APP_NAME" ] || fail "can't find $APP_NAME next to this installer. Open the Video Downloader disk image and run the installer from there."

# Only install the real app: its signature must be intact and it must be ours
codesign --verify --strict "$SRC/$APP_NAME" 2>/dev/null || fail "the app's signature doesn't check out, so it may have been changed."
ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$SRC/$APP_NAME/Contents/Info.plist" 2>/dev/null)
[ "$ID" = "$BUNDLE_ID" ] || fail "this isn't the Video Downloader app ($ID)."

DEST=/Applications
[ -w "$DEST" ] || DEST="$HOME/Applications"
mkdir -p "$DEST"
echo "Installing Video Downloader into $DEST ..."
osascript -e 'quit app "Video Downloader"' >/dev/null 2>&1 || true
sleep 1
rm -rf "$DEST/$APP_NAME"
ditto "$SRC/$APP_NAME" "$DEST/$APP_NAME" || fail "couldn't copy the app into $DEST."
codesign --verify --strict "$DEST/$APP_NAME" 2>/dev/null || fail "the copied app's signature doesn't check out."

# Clear the quarantine flag on this one app only
xattr -dr com.apple.quarantine "$DEST/$APP_NAME" 2>/dev/null || true
if xattr -r "$DEST/$APP_NAME" 2>/dev/null | grep -q com.apple.quarantine; then
  fail "couldn't clear the download flag on the app."
fi
echo "Done: Video Downloader is in $DEST and will open without the Open Anyway step."
echo "To get the download box in your browser, open Video Downloader and use the View menu: Add Chrome, Edge or Brave Extension, or Turn On Safari Extension."

# Python 3.10 or newer?
HAVE_PY=0
for c in /Library/Frameworks/Python.framework/Versions/*/bin/python3 /opt/homebrew/bin/python3 /usr/local/bin/python3 "$(command -v python3 2>/dev/null)"; do
  [ -x "$c" ] && "$c" -c 'import sys; sys.exit(0 if sys.version_info >= (3,10) else 1)' </dev/null 2>/dev/null && { HAVE_PY=1; break; }
done
if [ "$HAVE_PY" = "0" ]; then
  PKG=$(ls "$SRC"/Install\ Python*.pkg 2>/dev/null | head -1)
  if [ -n "$PKG" ]; then
    echo "This Mac needs Python 3.10 or newer. Opening python.org's installer: follow its steps, then open Video Downloader."
    [ "${VD_NO_OPEN:-0}" = "1" ] || open "$PKG"
  else
    echo "This Mac needs Python 3.10 or newer: install it from https://www.python.org/downloads/macos/"
  fi
else
  [ "${VD_NO_OPEN:-0}" = "1" ] || open "$DEST/$APP_NAME"
fi
exit 0
