#!/bin/bash
# Video Downloader for Mac, by Janeesh Jaleel.
# Started by "Video Downloader.app" (it replaces "Start Video Downloader.command").
# Does the setup the old .command did - Python 3.10+, a private environment, yt-dlp, Deno -
# and then runs the downloader (server.py). Its output is shown in the app's window.
# Safety: packages are pinned to exact versions and checked against their SHA-256 checksums
# (requirements.lock), only ready-made wheels are used (no build scripts run), and nothing
# is downloaded and run from a script on the internet. The app passes a one-time key on
# standard input; only server.py reads it, so every setup command below gets </dev/null.

APP_DIR="${VD_APP_DIR:-$(cd "$(dirname "$0")" && pwd)}"
DATA_DIR="${VD_DATA_DIR:-$HOME/Library/Application Support/Video Downloader}"
export VD_DATA_DIR="$DATA_DIR"
mkdir -p "$DATA_DIR" && cd "$DATA_DIR" || { echo "Can't open $DATA_DIR"; exit 1; }
export PATH="$HOME/.deno/bin:/opt/homebrew/bin:/usr/local/bin:/Library/Frameworks/Python.framework/Versions/Current/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
export PYTHONUNBUFFERED=1
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ENV_HINTS=1
# Keep a copy of this run's messages, so a failed start can be looked at (Show Details shows them too).
exec > >(tee "$DATA_DIR/last-start.log") 2>&1
echo "Starting Video Downloader ($(date))"

fail() { echo ""; echo "$1"; exit 1; }

# ---- 1. Find Python 3.10 or newer (macOS's built-in 3.9 is too old for YouTube) ----
# Looks everywhere Python is usually installed (python.org, Homebrew, PATH), checks each one's
# real version and uses the newest that is 3.10 or later. Nothing is installed from here.
find_python() {
  local best="" bestv=0 c v
  local cands=()
  for c in /Library/Frameworks/Python.framework/Versions/*/bin/python3 \
           /opt/homebrew/bin/python3 /opt/homebrew/bin/python3.[0-9]* /opt/homebrew/opt/python@3*/bin/python3 \
           /usr/local/bin/python3 /usr/local/bin/python3.[0-9]* /usr/local/opt/python@3*/bin/python3 \
           "$HOME/.pyenv/shims/python3" "$(command -v python3 2>/dev/null)"; do
    case "$c" in *-config|*t) continue ;; esac   # skip helper scripts and free-threaded builds
    [ -x "$c" ] && cands+=("$c")
  done
  for c in "${cands[@]}"; do
    v=$("$c" -c 'import sys, venv, ensurepip; print(sys.version_info[0]*100 + sys.version_info[1])' </dev/null 2>/dev/null) || continue
    if [ "$v" -ge 310 ] && [ "$v" -gt "$bestv" ]; then best="$c"; bestv="$v"; fi
  done
  echo "$best"
}

PY="$(find_python)"
if [ -z "$PY" ]; then
  FOUND=$(/usr/bin/python3 --version 2>/dev/null </dev/null || echo "none")
  echo "This app needs Python 3.10 or newer, and none was found. (Built-in Python: $FOUND)"
  echo "Install it from python.org: https://www.python.org/downloads/macos/"
  echo "(Download the latest 'macOS 64-bit universal2 installer', run it, then press Start Again.)"
  exit 1
fi
echo "Using $("$PY" --version)"

# ---- 2. Private environment ----
# Always use the environment's own Python by full path (never bare "python"/"pip" or "activate",
# which break when the folder moves or only python3 exists). Rebuilt if broken or too old.
VPY="$DATA_DIR/.venv/bin/python3"
if [ -d ".venv" ] && ! "$VPY" -c 'import sys, pip; sys.exit(0 if sys.version_info >= (3,10) else 1)' </dev/null 2>/dev/null; then
  echo "Rebuilding the private environment..."
  rm -rf "$DATA_DIR/.venv"
fi
if [ ! -d ".venv" ]; then
  echo "Setting things up (about a minute, first time only)..."
  "$PY" -m venv "$DATA_DIR/.venv" </dev/null || fail "Couldn't create the Python environment."
fi
[ -x "$VPY" ] || fail "The Python environment is incomplete. Delete $DATA_DIR/.venv and open the app again."
# Packages come only from the official Python package index (PyPI), over HTTPS
export PIP_INDEX_URL="https://pypi.org/simple" PIP_CONFIG_FILE=/dev/null
# Install the pinned packages once; later starts skip this while the lock file is unchanged.
LOCK_SUM=$(shasum -a 256 "$APP_DIR/requirements.lock" | cut -d' ' -f1)
if [ "$(cat "$DATA_DIR/.venv/.lock-installed" 2>/dev/null)" != "$LOCK_SUM" ]; then
  echo "Installing the download engine (exact versions, checksums verified)..."
  "$VPY" -m pip install -q --disable-pip-version-check --require-hashes --no-deps --only-binary :all: \
    -r "$APP_DIR/requirements.lock" </dev/null \
    || fail "Couldn't install what the app needs. Check the internet connection and open the app again."
  echo "$LOCK_SUM" > "$DATA_DIR/.venv/.lock-installed"
else
  echo "Download engine already installed."
fi
echo "yt-dlp version: $("$VPY" -c 'import yt_dlp; print(yt_dlp.version.__version__)' </dev/null)"

# ---- 3. Deno: yt-dlp needs it for YouTube ----
# Not installed from here: on some Macs Homebrew has to compile it (and Rust and LLVM) from
# source, which can take hours and kept the app from starting. Other sites work without it.
if ! command -v deno >/dev/null 2>&1; then
  echo "Note: YouTube downloads need Deno. To add it, run in Terminal:  brew install deno"
  echo "(Other sites work without it.)"
fi

echo "Starting the downloader..."
exec "$VPY" "$APP_DIR/server.py"
