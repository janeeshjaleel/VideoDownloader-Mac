#!/bin/bash
# Builds Video Downloader on this Mac from the code and puts it in Applications.
# An app you build yourself isn't marked as "downloaded", so macOS opens it with no
# "Open Anyway" step. Needs Xcode's command line tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "This needs Apple's command line tools. Run:  xcode-select --install"
  echo "then run this script again."
  exit 1
fi

SKIP_DMG=1 ./build_app.sh

DEST=/Applications
[ -w "$DEST" ] || DEST="$HOME/Applications"
mkdir -p "$DEST"
osascript -e 'quit app "Video Downloader"' >/dev/null 2>&1 || true
rm -rf "$DEST/Video Downloader.app"
ditto "dist/Video Downloader.app" "$DEST/Video Downloader.app"
codesign --verify --strict "$DEST/Video Downloader.app"
echo ""
echo "Installed: $DEST/Video Downloader.app"
open "$DEST/Video Downloader.app"
