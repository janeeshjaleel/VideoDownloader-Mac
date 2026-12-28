# Video Downloader for Mac

By **Janeesh Jaleel** ([janeeshjaleel](https://github.com/janeeshjaleel)).

A Mac app with its own icon and its own window: open it, paste a video link, choose a quality,
click **Download**. No browser tab, no Terminal window. It replaces the old
**Start Video Downloader.command**, so there's no Terminal window and nothing to `chmod`.

## Install it on your Mac (recommended: build it yourself)

Building it on your own Mac from this code means macOS doesn't treat it as a download, so it opens
straight away with no "Open Anyway" step, and you know exactly what's in it.

You need: Apple's command line tools (`xcode-select --install`, one time) and Git, which comes with
them. Then, in Terminal:

```
git clone https://github.com/janeeshjaleel/VideoDownloader-Mac.git
cd VideoDownloader-Mac
./install_local.sh
```

It builds the app, puts **Video Downloader** in Applications and opens it. To update later:
`git pull` in that folder, then `./install_local.sh` again.
(GitHub asks you to sign in for `git clone` because the repository is private.)

## Or download the .dmg

1. On the repository page open **Releases** and pick the newest **Video Downloader for Mac**.
2. Download **VideoDownloader-Mac.dmg** and double-click it. It holds four things:
   **Video Downloader**, the **Applications** folder, **Uninstall Video Downloader** and
   **Install Python 3.x.pkg** (python.org's own installer, checked against python.org's checksum and
   Apple's signature when the .dmg is built).
   If your Mac has no Python 3.10 or newer, double-click the Python installer first.
3. In the window that opens, drag **Video Downloader** onto the **Applications** folder, then eject the disk.
   (VideoDownloader-Mac.zip holds the same app, if you prefer a zip.)

## Open it

- Double-click **Video Downloader** in Applications, or open it from Launchpad or Spotlight.
  To keep it in the Dock, right-click its Dock icon → **Options → Keep in Dock**.
- The first time only: macOS says it can't check the app, because it isn't from the App Store.
  Right-click the app → **Open** → **Open**. (On newer macOS: **System Settings → Privacy & Security
  → Open Anyway**.)
- The window shows what it's doing while it sets itself up (about a minute the first time), then
  the downloader appears in the same window: a big paste box, a glowing Download button and a
  progress ring. **Show Details** shows the setup log.
- Keep the window open while you use it. Close it, or press ⌘Q, to stop.
- Videos are saved straight into your **Downloads** folder. The first time, macOS may ask to let
  Video Downloader use the Downloads folder: click **Allow**.

### Install with no Open Anyway step for the app

The .dmg also holds **Install Video Downloader.command**. It copies the app to Applications,
checks the app's signature is intact (so a changed copy is refused), clears macOS's "downloaded"
flag on that one app (`xattr -dr com.apple.quarantine`), and opens python.org's installer if the
Mac has no Python 3.10 or newer. Start it either way:

- **No prompts at all:** open Terminal, type `bash ` (with a space), drag
  **Install Video Downloader.command** from the disk image into the window, and press Return.
- **Double-click it:** macOS asks to allow the installer once (Privacy & Security → Open Anyway,
  since it came in the same download), then it installs the app without asking again.

This only skips Apple's check for Video Downloader itself, so only use it for this app.

## Convert a video to MP3

In the same window, click **Convert to MP3** at the top. Drop a video onto the box (or click it to choose one), pick **High quality (320 kbps)**, **Medium quality (192 kbps)** or **Low quality (128 kbps, smallest file)**, and click **Convert to MP3**. The MP3 goes to your Downloads folder, next to your other downloads. Your original video isn't changed, and the app keeps no copy of it.

The download box also offers MP3 in high, medium or low quality when you paste a link.

How it stays safe: the file must really be a video or audio file (programs renamed as videos are refused), the converter can't reach the internet even if the file asks it to, and the MP3 keeps only the sound (no pictures, tags or extras from the original). ffmpeg, which does the converting, is installed with the rest of the app's parts from pypi.org, pinned to an exact version with its checksum.

## Browser extension (Chrome, Edge, Brave)

The extension lets you download the video you're watching without copying the link.

1. Open Video Downloader and choose **View > Add Chrome, Edge or Brave Extension…**. A **Browser Extension** folder opens in Finder.
2. In your browser, open the Extensions page (`chrome://extensions`, `edge://extensions` or `brave://extensions`) and turn on **Developer mode**.
3. Click **Load unpacked** and choose the **Browser Extension** folder.

On YouTube, Instagram, TikTok, X, Facebook, Vimeo, Dailymotion, Reddit and Twitch, a small box appears in the corner when a video plays: **Download this video with Video Downloader?** Click **Download**, and the app opens with the link ready. On any other site, click the extension's icon in the toolbar. The first time, the browser asks to open Video Downloader: choose **Open** (tick "Always allow" to skip this next time).

How it stays safe:
- It asks for no access to your browsing history, cookies or other tabs. It only reads the page's address, and only when you click.
- Nothing is sent anywhere else: the address goes straight to the app on this Mac.
- The app accepts only `https://` addresses from the extension, and it only fills the box. Nothing downloads until you press **Download** in the app.

### Safari

The Safari extension comes inside the app, with the same box and toolbar button. Apple hasn't signed it, so Safari needs one setting:

1. In Safari, choose **Safari > Settings > Advanced** and tick **Show features for web developers**.
2. In the **Develop** menu, choose **Allow Unsigned Extensions** and enter your Mac password.
3. In **Safari > Settings > Extensions**, tick **Video Downloader** and allow it on the video sites you use.

Video Downloader's **View > Turn On Safari Extension…** shows these steps and opens Safari's settings. Safari turns step 2 off every time it quits, so you repeat step 2 after reopening Safari. To get rid of that step for you and your friends, the app has to be signed with a paid Apple Developer account (99 US dollars a year).

Firefox isn't supported: Mozilla has to sign Firefox extensions.

## Uninstall it

Open the .dmg and double-click **Uninstall Video Downloader** (the first time, macOS asks you to
allow it, like the app). It quits the app and moves the app and its setup files
(`~/Library/Application Support/Video Downloader`) to the Trash, so you can put them back.
Your videos in Downloads are kept. Python stays installed; remove it separately if you want.

## How it's protected

**Video only.** It saves the video file and nothing else: no subtitles, thumbnails, descriptions,
info files, comments or playlists, and it shows no thumbnail pictures, so the window fetches
nothing from the internet. Any extra file that turns up is deleted, and exactly one file reaches
Downloads.

**Checked before and after downloading.**
1. Before anything downloads: only secure `https://` links, never your own computer or network, and
   the link must lead to one single video whose file type is a video type, never a playlist,
   program, script, installer or archive. Sites that aren't well-known video sites need your OK.
2. The video then downloads into a private folder, and before it's moved to Downloads it's checked
   inside: it must really be a video by its contents (not a program or script with a video's name),
   an MP4 must have nothing hidden inside or after it, and, with ffmpeg installed, it may hold only
   picture and sound (no attached files). Anything that fails is deleted and the app says why.

- Only the app's own window can use the downloader: each launch makes a new random key that
  the app hands over privately, and anything without it (other programs, other websites) is refused.
- The download engine and everything it needs are pinned to exact versions and checked against
  their SHA-256 checksums (`app/requirements.lock`), from pypi.org only, as ready-made packages
  (no build scripts run). Nothing downloads and runs a script from the internet. To update yt-dlp,
  the lock file is regenerated with the new versions and the app rebuilt.
- Saved files can only land in your Downloads folder, with safe file names.
- No telemetry, no auto-start at login, no extra permissions (no entitlements).
- The window only shows the app's own page; any other link opens in your browser instead.
  The page loads nothing from other sites.
- The page only answers this Mac: it listens on 127.0.0.1, and refuses requests from other websites
  and look-alike addresses (DNS rebinding), so a web page can't start downloads behind your back.
- Warnings for shortened, look-alike or scam-looking links, and saved files can never run as programs.
- Pasted links never go into a shell command; they go straight to yt-dlp.
- Python, when missing, comes only from Homebrew, which checks its own downloads.
- The app is signed with the hardened runtime. It isn't signed with an Apple Developer ID or
  notarized, so a downloaded .dmg makes macOS ask you to confirm the first open. Building it yourself
  (above) avoids that; signing and notarizing with a Developer ID (Apple Developer Program) would too.

## What it needs (same as before)

- **Python 3.10 or newer**: https://www.python.org/downloads/macos/ (or `brew install python`).
  If it's missing, the app says so and opens that page.
- Recommended: **ffmpeg** for 1080p+/best quality and MP3 audio: `brew install ffmpeg`.
- **Deno** for YouTube: `brew install deno` (one time). The app doesn't install it itself, because
  Homebrew sometimes builds it from source, which can take hours. Other sites work without it.

The app keeps its own setup (Python environment) in `~/Library/Application Support/Video Downloader`.

## Build it yourself

GitHub builds and tests it on every change (`.github/workflows/build.yml`), on a Mac build machine,
and publishes each passing build of `main` as a Release with the .dmg.
On a Mac with Xcode's command line tools: `./build_app.sh`, then `./test_app.sh`.

| File | What it is |
| --- | --- |
| `Sources/VideoDownloaderApp.swift` | The app's window: starts the downloader, shows it inside the window, stops it on quit |
| `app/start.sh` | The setup the old .command did (Python, private environment, pinned yt-dlp), then runs `server.py` |
| `app/server.py`, `app/index.html` | The downloader page itself, unchanged except where it keeps saved copies |
| `Resources/` | The app's Info.plist and icon |
| `LICENSE` | Copyright Janeesh Jaleel |
| `install_local.sh` | Builds the app on your Mac and puts it in Applications |
| `app/requirements.lock` | Exact versions and checksums of everything the downloader installs |
| `tests/test_safety.py` | Checks the safety rules with disguised programs, hidden extras and attachments |
| `uninstaller/` | The uninstaller app's script |
| `scripts/get_python_installer.py` | Fetches and checks python.org's installer for the .dmg |
| `test_app.sh` | Opens the built app, uses the page, checks the protections, then quits it |

© 2026 Janeesh Jaleel. Only download videos you own or have permission to save.
