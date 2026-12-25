"""Safety checks of Video Downloader, without the internet: run with the app's Python,
    python3 tests/test_safety.py
It checks that links are refused before downloading when they aren't one safe video, and that a
downloaded file only reaches Downloads when it's a clean video, with every extra file deleted."""
import os
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TMP = Path(tempfile.mkdtemp(prefix="vd-test-"))
os.environ["VD_DATA_DIR"] = str(TMP / "data")
os.environ["VD_SAVE_DIR"] = str(TMP / "Downloads")
sys.stdin = open(os.devnull)
sys.path.insert(0, str(ROOT / "app"))
import server  # noqa: E402

failed = 0


def check(ok, what):
    global failed
    print(("PASS " if ok else "FAIL ") + what)
    failed += 0 if ok else 1


def box(kind: bytes, payload: bytes) -> bytes:
    return (8 + len(payload)).to_bytes(4, "big") + kind + payload


def mp4(extra: bytes = b"") -> bytes:
    return box(b"ftyp", b"isom\0\0\2\0isomiso2mp41") + box(b"moov", b"\0" * 600) + box(b"mdat", b"\1" * 2000) + extra


def write(d: Path, name: str, data: bytes) -> Path:
    d.mkdir(parents=True, exist_ok=True)
    p = d / name
    p.write_bytes(data)
    return p


# ---- Stage 1: before downloading ----
check(server.check_url("http://www.youtube.com/watch?v=x")[0] is not None, "plain http link is refused")
check(server.check_url("file:///etc/passwd")[0] is not None, "file:// link is refused")
check(server.check_url("https://127.0.0.1/video.mp4")[0] is not None, "link to this computer is refused")
check(server.check_url("https://example.com/setup.dmg")[0] is not None, "link to an installer is refused")
check(server.check_url("https://example.com/video.command")[0] is not None, "link to a script is refused")
b, w = server.check_url("https://www.youtube.com/watch?v=jNQXAC9IVRw")
check(b is None and not w, "real YouTube link is allowed with no warnings")
b, w = server.check_url("https://youtube-free-videos.example.top/watch")
check(b is None and len(w) >= 2, "look-alike site gets warnings to confirm first")
check(server.check_before_download({"_type": "playlist", "entries": [{}]}) is not None, "playlist is refused")
check(server.check_before_download({"ext": "exe", "url": "https://x.example/a"}) is not None, "a .exe behind the link is refused")
check(server.check_before_download({"ext": "zip", "url": "https://x.example/a"}) is not None, "a .zip behind the link is refused")
check(server.check_before_download({"ext": "mp4", "url": "http://x.example/a.mp4"}) is not None, "video over plain http is refused")
check(server.check_before_download({"ext": "mp4", "url": "https://x.example/a.mp4"}) is None, "a single https video is allowed")
opts = server.VIDEO_ONLY
check(all(not opts[k] for k in ("writesubtitles", "writeautomaticsub", "writethumbnail", "writeinfojson",
                                 "writedescription", "getcomments", "allow_playlist_files", "writelink"))
      and opts["noplaylist"], "yt-dlp is set to fetch the video only (no subtitles, thumbnails, info or playlists)")

# ---- Stage 2: after downloading, before Downloads ----
# The made-up test files below have no real picture or sound, so ffprobe's stream check is
# tested on its own at the end, with a real clip when ffmpeg is installed.
real_ffprobe = server._ffprobe_ok
server._ffprobe_ok = lambda p: (True, "")
d = TMP / "job1"
write(d, "clip.mp4", mp4())
write(d, "clip.en.vtt", b"WEBVTT\n\nsubtitle")
write(d, "clip.jpg", b"\xff\xd8\xff" + b"0" * 2000)
write(d, "clip.info.json", b"{}")
kept = server.keep_only_media(d)
left = sorted(p.name for p in d.iterdir())
check(kept.name == "clip.mp4" and left == ["clip.mp4"], f"only the video is kept, every extra file deleted ({left})")
saved = server.save_to_downloads(kept)
dl = sorted(p.name for p in (TMP / "Downloads").iterdir())
check(saved is not None and dl == ["clip.mp4"], f"exactly one file lands in Downloads ({dl})")

check(server.verify_media(write(TMP / "j2", "trick.mp4", b"MZ" + b"\0" * 4000)) is not None, "a Windows program renamed .mp4 is refused")
check(server.verify_media(write(TMP / "j3", "trick.mp4", b"\xcf\xfa\xed\xfe" + b"\0" * 4000)) is not None, "a Mac program renamed .mp4 is refused")
check(server.verify_media(write(TMP / "j4", "hidden.mp4", mp4(b"PK\x03\x04" + b"zipdata" * 200))) is not None, "a video with an archive hidden at the end is refused")
check(server.verify_media(write(TMP / "j5", "song.exe", mp4())) is not None, "a video file with a program's name (.exe) is refused")
check(server.verify_media(write(TMP / "j6", "clean.mp4", mp4())) is None, "a clean video passes")
try:
    server.keep_only_media(write(TMP / "j7", "evil.mp4", b"#!/bin/sh\nrm -rf ~\n" + b"#" * 2000).parent)
    check(False, "a script pretending to be a video is refused and deleted")
except RuntimeError:
    check(not (TMP / "j7").exists(), "a script pretending to be a video is refused and deleted")

server._ffprobe_ok = real_ffprobe
import shutil, subprocess  # noqa: E401
if shutil.which("ffmpeg") and shutil.which("ffprobe"):
    j = TMP / "j8"
    j.mkdir()
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc=duration=1:size=160x120", "-f", "lavfi",
                    "-i", "sine=duration=1", "-shortest", str(j / "real.mkv")], check=True)
    check(server.verify_media(j / "real.mkv") is None, "a real video clip passes the ffprobe check")
    subprocess.run(["ffmpeg", "-v", "error", "-i", str(j / "real.mkv"), "-attach", str(ROOT / "LICENSE"),
                    "-metadata:s:t", "mimetype=text/plain", "-c", "copy", str(j / "attached.mkv")], check=True)
    check(server.verify_media(j / "attached.mkv") is not None, "a video with a file attached inside it is refused")
    check(server.verify_media(write(TMP / "j9", "fake.webm", b"\x1a\x45\xdf\xa3" + b"\0" * 4000)) is not None,
          "a fake video with no picture or sound is refused")
else:
    print("NOTE ffmpeg isn't installed here, so the stream check (ffprobe) wasn't tested")

print("----")
print("all safety checks passed" if not failed else f"{failed} safety check(s) failed")
sys.exit(1 if failed else 0)
