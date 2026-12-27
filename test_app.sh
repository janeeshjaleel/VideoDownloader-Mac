#!/bin/bash
# Tests the built app on a Mac (run by GitHub's Mac build machine):
#  1. checks the bundle (signature, hardened runtime, both chips, .dmg, files),
#  2. opens the app the way Finder does and checks its window, that no browser opens,
#     and that its downloader refuses anyone without the app's one-time key,
#  3. runs the same downloader with a known test key to try the protections and a real download,
#  4. quits the app and checks the downloader stopped with it.
# Results go to test-results/RESULT.txt, with screenshots.
cd "$(dirname "$0")"
APP="dist/Video Downloader.app"
RES="$APP/Contents/Resources/app"
DATA="$HOME/Library/Application Support/Video Downloader"
OUT=test-results
mkdir -p "$OUT"
R="$OUT/RESULT.txt"
: > "$R"
FAILED=0
pass() { echo "PASS $1" | tee -a "$R"; }
fail() { echo "FAIL $1" | tee -a "$R"; FAILED=1; }
note() { echo "NOTE $1" | tee -a "$R"; }
code() { curl -s -o /dev/null -m 5 -w '%{http_code}' "$@"; }

# ---- 1. The bundle ----
plutil -lint "$APP/Contents/Info.plist" >/dev/null && pass "Info.plist is valid" || fail "Info.plist is invalid"
codesign --verify --strict "$APP" && pass "app signature is valid" || fail "app signature is invalid"
codesign -d --verbose=2 "$APP" 2>&1 | grep -q "flags=.*runtime" && pass "hardened runtime is on" || fail "hardened runtime is off"
codesign -d --entitlements - "$APP" 2>/dev/null | grep -q "<key>" && fail "app has entitlements" || pass "app asks for no extra permissions (no entitlements)"
APPEX="$APP/Contents/PlugIns/Video Downloader Safari.appex"
if [ -d "$APPEX" ] && codesign --verify --strict "$APPEX"; then pass "Safari extension is inside the app and its signature is valid"; else fail "Safari extension is missing or its signature is invalid"; fi
ENT=$(codesign -d --entitlements - "$APPEX" 2>/dev/null)
echo "$ENT" | grep -q "app-sandbox" && pass "Safari extension runs in Apple's sandbox" || fail "Safari extension isn't sandboxed"
echo "$ENT" | grep -q "network\|files\|device" && fail "Safari extension asks for network, file or device access" || pass "Safari extension asks for no network, file or device access"
lipo -info "$APPEX/Contents/MacOS/VideoDownloaderSafari" | grep -q "x86_64 arm64\|arm64 x86_64" && pass "Safari extension runs on Apple silicon and Intel" || fail "Safari extension isn't built for both kinds of Mac"
[ "$(/usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionPointIdentifier' "$APPEX/Contents/Info.plist")" = "com.apple.Safari.web-extension" ] && pass "Safari extension is declared as a Safari web extension" || fail "Safari extension's Info.plist is wrong"
# Apple's own converter reads the extension the way Safari does and reports anything Safari can't use.
T=$(mktemp -d); cp -R "$APPEX/Contents/Resources" "$T/res"
if xcrun safari-web-extension-converter "$T/res" --project-location "$T/proj" --app-name VDCheck --bundle-identifier com.example.vdcheck \
     --macos-only --no-open --no-prompt --force > "$OUT/safari-check.txt" 2>&1; then
  grep -qi "not supported\|warning" "$OUT/safari-check.txt" && note "Safari check notes: $(grep -i 'not supported\|warning' "$OUT/safari-check.txt" | head -3 | tr '\n' ' ')"
  pass "Apple's Safari extension converter accepts the extension"
else
  fail "Apple's Safari extension converter rejected the extension: $(tail -3 "$OUT/safari-check.txt")"
fi
rm -rf "$T"
ARCHS=$(lipo -archs "$APP/Contents/MacOS/VideoDownloader")
[[ "$ARCHS" == *arm64* && "$ARCHS" == *x86_64* ]] && pass "runs on Apple silicon and Intel ($ARCHS)" || fail "architectures: $ARCHS"
[ -f dist/VideoDownloader-Mac.dmg ] && hdiutil verify dist/VideoDownloader-Mac.dmg >/dev/null 2>&1 && pass "installer disk image (.dmg) is valid" || fail "disk image missing or damaged"
MNT=$(mktemp -d)
if hdiutil attach -nobrowse -readonly -mountpoint "$MNT" dist/VideoDownloader-Mac.dmg >/dev/null 2>&1; then
  ls -1 "$MNT" | tee -a "$R"
  [ -d "$MNT/Video Downloader.app" ] && pass ".dmg has Video Downloader" || fail ".dmg is missing the app"
  [ -d "$MNT/Uninstall Video Downloader.app" ] && pass ".dmg has the uninstaller" || fail ".dmg is missing the uninstaller"
  [ -x "$MNT/Install Video Downloader.command" ] && pass ".dmg has the installer" || fail ".dmg is missing the installer"
  [ -L "$MNT/Applications" ] && pass ".dmg has the Applications shortcut" || fail ".dmg is missing the Applications shortcut"
  if [ -n "${PYTHON_PKG_DIR:-}" ]; then
    P=$(ls "$MNT"/Install\ Python*.pkg 2>/dev/null | head -1)
    if [ -n "$P" ] && pkgutil --check-signature "$P" | grep -q "Python Software Foundation"; then
      pass ".dmg has python.org's Python installer, signed by the Python Software Foundation ($(basename "$P"))"
    else
      fail ".dmg is missing a correctly signed Python installer"
    fi
  fi
  codesign --verify --strict "$MNT/Uninstall Video Downloader.app" && pass "uninstaller signature is valid" || fail "uninstaller signature is invalid"
  hdiutil detach "$MNT" >/dev/null 2>&1
else
  fail "couldn't open the .dmg"
fi
[ -f "$APP/Contents/Resources/AppIcon.icns" ] && pass "app icon is in the bundle" || fail "app icon missing"
for f in server.py index.html requirements.lock start.sh; do
  [ -f "$RES/$f" ] || fail "missing $f in the bundle"
done
[ -x "$RES/start.sh" ] && pass "downloader files are in the bundle" || fail "start.sh is not runnable"
[ -f "$APP/Contents/Resources/extension/manifest.json" ] && pass "browser extension is in the bundle" || fail "browser extension missing from the bundle"
grep -q "curl\|wget" "$RES/start.sh" && fail "setup downloads and runs a script from the internet" || pass "setup runs no script from the internet"

# ---- 2. Open it the way Finder does ----
open "$APP" && pass "app opened" || fail "app did not open"
sleep 4; screencapture -x "$OUT/app-starting.png" 2>/dev/null && note "screenshot of the start screen saved"
PORT=""
for i in $(seq 1 150); do # up to 5 minutes for the first-time setup
  for p in $(seq 5050 5099); do
    c=$(code "http://127.0.0.1:$p/api/env")
    if [ "$c" != "000" ]; then PORT=$p; break 2; fi
  done
  sleep 2
done
if [ -z "$PORT" ]; then
  fail "downloader never started"
  echo "---- app's setup messages ----" | tee -a "$R"
  cat "$DATA/last-start.log" 2>&1 | tail -40 | tee -a "$R"
  pgrep -fl "start.sh|pip|brew|server.py" | tee -a "$R"
else
  pass "downloader started on port $PORT, on this Mac only (127.0.0.1)"
  sleep 6
  if pgrep -x Safari >/dev/null || pgrep -x "Google Chrome" >/dev/null; then
    fail "a web browser opened (the page should show in the app's own window)"
  else
    pass "no web browser opened: the page shows in the app's own window"
  fi
  pgrep -x VideoDownloader >/dev/null && pass "app window is running" || fail "app is not running"
  PYV=$(grep -m1 "^Using Python" "$DATA/last-start.log" 2>/dev/null)
  [ -n "$PYV" ] && pass "found a new enough Python by itself ($PYV)" || fail "no 'Using Python' line in the setup log"
  screencapture -x "$OUT/app-window.png" 2>/dev/null && note "screenshot of the app window saved" || note "screenshot not possible here"
  # Night look: switch the Mac to Dark appearance and take a second picture, then switch back
  if osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true' >/dev/null 2>&1; then
    sleep 3; screencapture -x "$OUT/app-window-dark.png" 2>/dev/null && note "screenshot in Dark appearance saved"
    osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false' >/dev/null 2>&1
  else
    note "couldn't switch the build machine to Dark appearance for a second picture"
  fi
  [ "$(code "http://127.0.0.1:$PORT/api/env")" = "403" ] && pass "another program without the app's key is refused" || fail "downloader answered without the key"
  [ "$(code "http://127.0.0.1:$PORT/?t=wrong-key-wrong-key-wrong-key-wrong")" = "403" ] && pass "a wrong key is refused" || fail "a wrong key was accepted"
  LAN=$(ipconfig getifaddr en0 2>/dev/null)
  if [ -n "$LAN" ]; then
    [ "$(code "http://$LAN:$PORT/")" = "000" ] && pass "other computers on the network can't reach it ($LAN)" || fail "reachable from the network on $LAN"
  fi
  ps -axww -o args= | grep -v grep | grep -q "t=[0-9a-f]\{64\}" && fail "the app's key shows in the process list" || pass "the app's key isn't visible to other programs in the process list"
  ls "$HOME/Library/LaunchAgents" 2>/dev/null | grep -qi videodownloader && fail "app installed a launch agent" || pass "app adds nothing that starts by itself (no launch agents)"

  SAFARI_OK=""
  for i in 1 2 3 4 5; do pluginkit -m -A -i com.janeeshjaleel.videodownloader.safari 2>/dev/null | grep -q videodownloader && { SAFARI_OK=1; break; }; sleep 2; done
  [ -n "$SAFARI_OK" ] && pass "macOS registered the Safari extension when the app opened (Safari can list it)" || fail "macOS didn't register the Safari extension"
  # ---- Links from the browser extension (videodownloader://download?url=...) ----
  looks() { local n; n=$(grep -c "^Looking up a video on" "$DATA/last-start.log" 2>/dev/null); echo "${n:-0}"; }
  B=$(looks)
  open "videodownloader://download?url=javascript%3Aalert(1)" 2>/dev/null
  open "videodownloader://download?url=http%3A%2F%2Fexample.com%2Fvideo" 2>/dev/null
  open "videodownloader://download?url=file%3A%2F%2F%2Fetc%2Fpasswd" 2>/dev/null
  open "videodownloader://other?url=https%3A%2F%2Fexample.com%2Fvideo" 2>/dev/null
  sleep 5
  [ "$(looks)" = "$B" ] && pass "unsafe links sent to the app are ignored (javascript:, http:, file:, wrong command)" \
                        || fail "the app accepted an unsafe link from outside"
  open "videodownloader://download?url=https%3A%2F%2Farchive.org%2Fdetails%2FPopeye_forPresident" && sleep 8
  if [ "$(looks)" -gt "$B" ] && tail -5 "$DATA/last-start.log" | grep -q "Looking up a video on archive.org"; then
    pass "a link from the browser extension opens in the app, ready to download"
  else
    fail "a link from the browser extension didn't reach the app"
  fi
  screencapture -x "$OUT/app-link-from-browser.png" 2>/dev/null && note "screenshot of a link sent from the browser saved"
  NOW=$(ls "$HOME/Downloads" | wc -l)
  sleep 5
  [ "$(ls "$HOME/Downloads" | wc -l)" = "$NOW" ] && pass "a link from the browser doesn't download until you press Download" \
                                                || fail "a link from the browser started a download by itself"
fi

# ---- 3. The same downloader, with a known test key ----
PY="$DATA/.venv/bin/python"
TK="test-key-0123456789abcdefghijklmnopqrstuvwxyz"
JAR="$OUT/cookies.txt"
TP=5199
if [ -x "$PY" ]; then
  printf '%s\n' "$TK" | VD_DATA_DIR="$DATA" VD_SAVE_DIR="$HOME/Downloads" VD_NO_BROWSER=1 PORT=$TP "$PY" "$RES/server.py" > "$OUT/test-server.log" 2>&1 &
  SPID=$!
  for i in $(seq 1 30); do [ "$(code "http://127.0.0.1:$TP/")" != "000" ] && break; sleep 1; done
  B="http://127.0.0.1:$TP"
  [ "$(code -c "$JAR" "$B/?t=$TK")" = "303" ] && pass "the right key opens the downloader" || fail "the right key was refused"
  curl -sf -b "$JAR" "$B/" | grep -qi "<html" && pass "downloader page loads" || fail "downloader page did not load"
  curl -sf -b "$JAR" -D - "$B/" -o /dev/null | grep -qi "content-security-policy" && pass "page has a strict content security policy" || fail "no content security policy"
  X=$(curl -s -b "$JAR" -H 'Content-Type: application/json' -d '{"url":"https://127.0.0.1/evil.command"}' "$B/api/download")
  echo "$X" | grep -qi "blocked" && pass "link to this computer / a program file is blocked" || fail "unsafe link was not blocked: $X"
  X=$(curl -s -b "$JAR" -H 'Content-Type: application/json' -d '{"url":"http://www.youtube.com/watch?v=jNQXAC9IVRw"}' "$B/api/download")
  echo "$X" | grep -q "https" && pass "plain http links are refused" || fail "http link was not refused: $X"
  X=$(curl -s -b "$JAR" -H 'Content-Type: application/json' -d '{"url":"file:///etc/passwd"}' "$B/api/download")
  echo "$X" | grep -q "Only http" && pass "file:// links are blocked" || fail "file link was not blocked: $X"
  [ "$(code -b "$JAR" -X POST -H 'Content-Type: application/json' -H 'Origin: https://evil.example' -d '{"url":"https://example.com"}' "$B/api/download")" = "403" ] && pass "requests from other websites are refused" || fail "request from another website was accepted"
  [ "$(code -b "$JAR" -H 'Host: evil.example' "$B/api/env")" = "403" ] && pass "DNS-rebinding trick is refused" || fail "wrong Host header was accepted"

  BEFORE=$(ls -A "$HOME/Downloads" 2>/dev/null | wc -l | tr -d ' ')
  U="https://archive.org/details/Popeye_forPresident"
  X=$(curl -s -b "$JAR" -H 'Content-Type: application/json' -d "{\"url\":\"$U\",\"quality\":\"360\",\"confirmed\":true}" "$B/api/download")
  ID=$(echo "$X" | python3 -c 'import sys,json; print(json.load(sys.stdin).get("id",""))' 2>/dev/null)
  ST=""
  if [ -n "$ID" ]; then
    for i in $(seq 1 120); do
      ST=$(curl -s -b "$JAR" "$B/api/status/$ID")
      echo "$ST" | grep -q '"status":"\(done\|error\)"' && break
      sleep 3
    done
  fi
  if echo "$ST" | grep -q '"status":"done"'; then
    pass "real download from archive.org worked"
    echo "$ST" | grep -q '"saved_to":".*/Downloads/' && pass "video was saved in the Downloads folder ($ST)" || fail "video was not saved in Downloads: $ST"
    AFTER=$(ls -A "$HOME/Downloads" | wc -l | tr -d ' ')
    [ $((AFTER - BEFORE)) -eq 1 ] && pass "exactly one file was added to Downloads (the video, no extras)" || fail "Downloads got $((AFTER - BEFORE)) new files"
    ls -A "$HOME/Downloads" | grep -qiE '\.(vtt|srt|jpg|webp|png|json|description)$' && fail "an extra file (subtitles, picture or info) reached Downloads" || pass "no subtitles, pictures or info files in Downloads"
    LEFT=$(ls -A "$DATA/downloads" 2>/dev/null | wc -l | tr -d ' ')
    [ "$LEFT" = "0" ] && pass "the private work folder was emptied" || fail "work folder still holds $LEFT item(s)"
  else
    note "real download from archive.org did not finish (depends on the site): ${ST:-$X}"
  fi
  kill $SPID 2>/dev/null
else
  fail "the app's Python environment wasn't set up"
fi

# ---- Safety checks without the internet (programs disguised as videos, hidden extras, attachments) ----
if [ -x "$PY" ]; then
  "$PY" -I tests/test_safety.py > "$OUT/safety.txt" 2>&1 && pass "safety checks all passed (see safety.txt)" || fail "safety checks failed: $(tail -3 "$OUT/safety.txt")"
  cat "$OUT/safety.txt"
  "$PY" -I tests/test_extension.py > "$OUT/extension.txt" 2>&1 && pass "browser extension checks passed in Chrome (see extension.txt)" || fail "browser extension checks failed: $(grep FAIL "$OUT/extension.txt" | head -3)"
  cat "$OUT/extension.txt"
  CH="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  if [ -x "$CH" ]; then
    T=$(mktemp -d); cp -R "$APP/Contents/Resources/extension" "$T/ext"
    "$CH" --user-data-dir="$T/profile" --no-first-run --pack-extension="$T/ext" --no-message-box >/dev/null 2>&1 &
    CP=$!; for i in $(seq 1 30); do [ -f "$T/ext.crx" ] && break; sleep 1; done; kill $CP 2>/dev/null
    [ -f "$T/ext.crx" ] && pass "Chrome accepts the extension's manifest (it packs without errors)" || fail "Chrome couldn't pack the extension"
    rm -rf "$T"
  else
    note "Google Chrome isn't on this machine: manifest check skipped"
  fi
fi

# ---- 4. Quit like Cmd-Q, and check the downloader stopped too ----
screencapture -x "$OUT/app-window-later.png" 2>/dev/null || true
osascript -e 'quit app "Video Downloader"' || true
sleep 5
if [ -n "$PORT" ] && [ "$(code "http://127.0.0.1:$PORT/api/env")" != "000" ]; then
  fail "downloader kept running after the app quit"
else
  pass "quitting the app stops the downloader"
fi
pgrep -f "Resources/app/server.py" >/dev/null && fail "server.py still running after quit" || true

# ---- 5. The installer: run it on a copy marked as downloaded, check the flag is cleared ----
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
cp "installer/Install Video Downloader.command" "$STAGE/"
xattr -w com.apple.quarantine "0083;$(printf %x "$(date +%s)");Safari;" "$STAGE/Video Downloader.app"
xattr -p com.apple.quarantine "$STAGE/Video Downloader.app" >/dev/null 2>&1 && note "test copy is marked as downloaded"
if VD_NO_OPEN=1 bash "$STAGE/Install Video Downloader.command" </dev/null | tee -a "$R"; then
  [ -d "/Applications/Video Downloader.app" ] && pass "installer put the app in Applications" || fail "installer didn't install the app"
  xattr -r "/Applications/Video Downloader.app" 2>/dev/null | grep -q com.apple.quarantine \
    && fail "installed app still has the download flag" || pass "installer cleared the download flag on the installed app"
  codesign --verify --strict "/Applications/Video Downloader.app" && pass "installed app's signature is intact" || fail "installed app's signature is broken"
else
  fail "installer failed"
fi
# A changed app must be refused
TAMP=$(mktemp -d); cp -R "$APP" "$TAMP/"; cp "$STAGE/Install Video Downloader.command" "$TAMP/"
echo "# changed" >> "$TAMP/Video Downloader.app/Contents/Resources/app/server.py"
if VD_NO_OPEN=1 bash "$TAMP/Install Video Downloader.command" </dev/null >/dev/null 2>&1; then
  fail "installer accepted a changed app"
else
  pass "installer refuses an app that was changed after it was built"
fi
rm -rf "$STAGE" "$TAMP"

# ---- 6. The uninstaller: run its script on the installed copy, check it's all gone ----
touch "$HOME/Downloads/keep-me-test.mp4"
if bash "dist/Uninstall Video Downloader.app/Contents/Resources/uninstall.sh" "$HOME" | tee -a "$R"; then
  [ ! -e "/Applications/Video Downloader.app" ] && pass "uninstaller removed the app" || fail "app still in Applications"
  [ ! -e "$DATA" ] && pass "uninstaller removed the setup files" || fail "setup files still there"
  ls "$HOME/.Trash" | grep -q "Video Downloader" && pass "removed items are in the Trash (can be put back)" || fail "removed items aren't in the Trash"
  [ -e "$HOME/Downloads/keep-me-test.mp4" ] && pass "uninstaller kept the videos in Downloads" || fail "uninstaller touched Downloads"
else
  fail "uninstaller script failed"
fi
rm -f "$HOME/Downloads/keep-me-test.mp4"
rm -f "$JAR"

echo "----"; cat "$R"
exit $FAILED
