#!/bin/bash
# Removes Video Downloader from this Mac (by Janeesh Jaleel). Everything goes to the Trash, so it
# can be put back. Videos already in Downloads are kept. Used by "Uninstall Video Downloader.app".
set -u
HOME_DIR="${1:-$HOME}"   # the user's home, passed in so it's right even when run with admin rights
STAMP=$(date +%Y%m%d-%H%M%S)
TRASH="$HOME_DIR/.Trash"
mkdir -p "$TRASH"

# Stop the app and its downloader if they're running
osascript -e 'quit app "Video Downloader"' >/dev/null 2>&1 || true
pkill -f "Video Downloader.app/Contents/Resources/app/server.py" >/dev/null 2>&1 || true
sleep 1

to_trash() {
  local p="$1" name
  [ -e "$p" ] || return 0
  name="$(basename "$p")"
  if [ -e "$TRASH/$name" ]; then
    local base="${name%.app}" ext=""
    [ "$base" != "$name" ] && ext=".app"
    name="$base $STAMP$ext"
  fi
  if mv "$p" "$TRASH/$name" 2>/dev/null; then
    echo "Moved to Trash: $p"
  else
    echo "Couldn't move (needs admin): $p"
    return 1
  fi
}

STATUS=0
to_trash "/Applications/Video Downloader.app" || STATUS=2
to_trash "$HOME_DIR/Applications/Video Downloader.app" || STATUS=2
to_trash "$HOME_DIR/Library/Application Support/Video Downloader" || STATUS=2
for d in "Caches/com.janeeshjaleel.videodownloader" "WebKit/com.janeeshjaleel.videodownloader" \
         "HTTPStorages/com.janeeshjaleel.videodownloader" "Saved Application State/com.janeeshjaleel.videodownloader.savedState"; do
  rm -rf "$HOME_DIR/Library/$d" 2>/dev/null
done
rm -f "$HOME_DIR/Library/Preferences/com.janeeshjaleel.videodownloader.plist" 2>/dev/null
exit $STATUS
