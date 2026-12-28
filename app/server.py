"""
Video Downloader - a small local web app, by Janeesh Jaleel.
Paste a video URL in the page and it downloads the video to your computer.

Run:  python server.py   then open http://127.0.0.1:5000
"""
import hmac
import os
import secrets
import shutil
import sys
import threading
import uuid
from pathlib import Path

from flask import Flask, jsonify, redirect, request, send_file, send_from_directory
import yt_dlp

BASE = Path(__file__).resolve().parent
# The Mac app keeps its data in ~/Library/Application Support/Video Downloader (VD_DATA_DIR),
# because the app bundle itself is read-only. Run by hand, it uses this folder as before.
DATA = Path(os.environ.get("VD_DATA_DIR") or BASE)
DOWNLOADS = DATA / "downloads"  # work folder while a video downloads
DOWNLOADS.mkdir(parents=True, exist_ok=True)
# Finished videos go straight to your Downloads folder.
SAVE_DIR = Path(os.environ.get("VD_SAVE_DIR") or (Path.home() / "Downloads"))


def _find_ffmpeg():
    """ffmpeg comes with the app's pinned packages (imageio-ffmpeg); one already on the Mac also works."""
    exe = shutil.which("ffmpeg")
    if exe:
        return exe
    try:
        import imageio_ffmpeg
        exe = imageio_ffmpeg.get_ffmpeg_exe()
        return exe if exe and os.path.isfile(exe) else None
    except Exception:  # noqa: BLE001
        return None


FFMPEG = _find_ffmpeg()
HAS_FFMPEG = FFMPEG is not None

import ipaddress
import socket
from urllib.parse import urlparse

# ---------------- Safety checks ----------------
MEDIA_EXTS = {".mp4", ".m4v", ".mov", ".webm", ".mkv", ".flv", ".3gp", ".ts",
              ".mp3", ".m4a", ".aac", ".ogg", ".opus", ".wav", ".flac"}
SHORTENERS = {"bit.ly", "tinyurl.com", "t.co", "goo.gl", "ow.ly", "is.gd", "buff.ly",
              "cutt.ly", "rebrand.ly", "shorturl.at", "rb.gy", "tiny.cc"}
RISKY_TLDS = {"zip", "mov", "xyz", "top", "click", "country", "gq", "tk", "ml", "cf", "ga",
              "work", "support", "rest", "cam", "loan"}
KNOWN_SITES = {"youtube.com", "youtu.be", "instagram.com", "tiktok.com", "x.com", "twitter.com",
               "facebook.com", "fb.watch", "vimeo.com", "dailymotion.com", "reddit.com",
               "twitch.tv", "linkedin.com", "soundcloud.com", "pinterest.com", "threads.net"}
BAD_EXT_IN_URL = (".exe", ".dmg", ".pkg", ".app", ".zip", ".rar", ".7z", ".scr", ".bat",
                  ".cmd", ".command", ".sh", ".msi", ".jar", ".apk", ".js", ".vbs", ".iso")


def check_url(url: str):
    """Return (blocked_reason or None, [warnings])."""
    warnings = []
    if len(url) > 2000:
        return "That link is unusually long.", []
    p = urlparse(url)
    if p.scheme == "http":
        return "Only secure https:// links are allowed.", []
    if p.scheme != "https":
        return "Only https:// links are allowed.", []
    host = (p.hostname or "").lower()
    if not host:
        return "That doesn't look like a valid link.", []

    # Block links pointing at your own computer or home network
    try:
        ip = ipaddress.ip_address(host)
        is_ip = True
    except ValueError:
        ip, is_ip = None, False
        try:
            ip = ipaddress.ip_address(socket.gethostbyname(host))
        except Exception:  # noqa: BLE001
            pass
    if ip and (ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved):
        return "Links to your own computer or local network are blocked.", []

    path = p.path.lower()
    if path.endswith(BAD_EXT_IN_URL):
        return "This link points to a program or archive, not a video. Blocked.", []

    if is_ip:
        warnings.append("Uses a raw IP address instead of a website name.")
    if "xn--" in host:
        warnings.append("Domain uses special characters that can imitate real sites (punycode).")
    if "@" in p.netloc:
        warnings.append("Contains '@' in the address - a common trick to hide the real site.")
    base = ".".join(host.split(".")[-2:])
    if base in SHORTENERS:
        warnings.append("Shortened link - the real destination is hidden.")
    if host.rsplit(".", 1)[-1] in RISKY_TLDS:
        warnings.append(f"The .{host.rsplit('.', 1)[-1]} domain ending is often used for spam/scams.")
    if host.count(".") >= 4:
        warnings.append("Has many sub-domains, which is common in fake sites.")
    is_real = any(host == k or host.endswith("." + k) for k in KNOWN_SITES)
    for k in ([] if is_real else KNOWN_SITES):
        name = k.split(".")[0]
        if len(name) >= 4 and name in host:
            warnings.append(f"Mentions '{name}' but is NOT the real {k}. Possible look-alike.")
            break
    if not is_real and not any(w.startswith("Mentions") for w in warnings):
        warnings.append("This isn't one of the well-known video sites. Only continue if you trust it.")
    return None, warnings


def looks_like_media(path: Path) -> bool:
    """Check the file's real content (magic bytes), not just its name."""
    if path.suffix.lower() not in MEDIA_EXTS:
        return False
    with open(path, "rb") as f:
        h = f.read(16)
    return (
        h[4:8] == b"ftyp"                      # mp4 / m4a / mov / 3gp
        or h[:4] == b"\x1a\x45\xdf\xa3"        # webm / mkv
        or h[:3] == b"FLV"
        or h[:3] == b"ID3" or h[:2] in (b"\xff\xfb", b"\xff\xf3", b"\xff\xf2", b"\xff\xf1", b"\xff\xf9")  # mp3/aac
        or h[:4] == b"OggS" or h[:4] == b"fLaC"
        or (h[:4] == b"RIFF" and h[8:12] == b"WAVE")
        or h[:1] == b"\x47"                    # MPEG-TS
    )


def unique_path(p: Path) -> Path:
    """video.mp4 -> video (2).mp4 if a file with that name is already there."""
    if not p.exists():
        return p
    for n in range(2, 1000):
        q = p.with_name(f"{p.stem} ({n}){p.suffix}")
        if not q.exists():
            return q
    return p.with_name(f"{p.stem} {uuid.uuid4().hex[:6]}{p.suffix}")


def save_to_downloads(f: Path):
    """Move a finished video into the Downloads folder. Returns the new path, or None if it can't."""
    try:
        if f.is_symlink():
            raise RuntimeError("refusing a link")
        SAVE_DIR.mkdir(parents=True, exist_ok=True)
        name = f.name.replace("/", "_").replace(":", "_").lstrip(".") or f"video{f.suffix}"
        dest = unique_path(SAVE_DIR / name)
        if dest.resolve().parent != SAVE_DIR.resolve():
            raise RuntimeError("refusing a file name outside Downloads")
        shutil.move(str(f), str(dest))
        return dest
    except Exception as e:  # noqa: BLE001
        print(f"  Couldn't save to {SAVE_DIR}: {e}")
        return None


# Video only: yt-dlp may fetch and save the video itself and nothing else. Every option that
# writes or downloads an extra (subtitles, thumbnails, descriptions, info files, comments,
# playlists, links, chapters, annotations) is switched off, here and for the info lookup.
VIDEO_ONLY = {
    "noplaylist": True,
    "playlist_items": "1",
    "writesubtitles": False,
    "writeautomaticsub": False,
    "writethumbnail": False,
    "write_all_thumbnails": False,
    "writeinfojson": False,
    "writedescription": False,
    "writeannotations": False,
    "writelink": False,
    "writeurllink": False,
    "writewebloclink": False,
    "writedesktoplink": False,
    "getcomments": False,
    "allow_playlist_files": False,
    "embedsubtitles": False,
    "embedthumbnail": False,
    "mark_watched": False,
    "cachedir": False,
    "call_home": False,
    "check_formats": False,
    "quiet": True,
    "no_warnings": True,
}


VIDEO_EXTS = {".mp4", ".m4v", ".mov", ".webm", ".mkv", ".mp3", ".m4a", ".aac", ".ogg", ".opus"}
MP4_BOXES = {b"ftyp", b"moov", b"mdat", b"free", b"skip", b"wide", b"uuid", b"meta", b"moof",
             b"mfra", b"sidx", b"styp", b"pdin", b"prft", b"emsg", b"ssix", b"udta"}
EXEC_SIGNATURES = (b"MZ", b"\x7fELF", b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe",
                   b"PK\x03\x04", b"#!", b"\xfe\xed\xfa")


def check_before_download(info: dict):
    """Stage 1, before anything is downloaded: the link must be one single video (or audio) whose
    file type is a video type, never a playlist, a program, an archive or anything else."""
    if info.get("_type") in ("playlist", "multi_video") or info.get("entries"):
        return "This link is a playlist. Paste the link of one video."
    ext = "." + str(info.get("ext") or "").lower().lstrip(".")
    if ext not in VIDEO_EXTS:
        return f"Blocked before downloading: this link gives a '{ext}' file, which isn't a video."
    for f in (info.get("requested_formats") or [info]):
        url = str(f.get("url") or "")
        if url and not url.startswith("https://"):
            return "Blocked before downloading: the video isn't sent over a secure (https) connection."
        if urlparse(url).path.lower().endswith(BAD_EXT_IN_URL):
            return "Blocked before downloading: the file behind this link is a program or archive."
    return None


def _mp4_is_clean(path: Path) -> bool:
    """Walk an MP4/MOV's top-level boxes: every box must be a known kind and they must fill the file
    exactly, so nothing (like a hidden program or archive) is tacked on."""
    size = path.stat().st_size
    pos = 0
    with open(path, "rb") as fh:
        while pos < size:
            fh.seek(pos)
            head = fh.read(16)
            if len(head) < 8:
                return False
            n = int.from_bytes(head[:4], "big")
            kind = head[4:8]
            if n == 1:
                n = int.from_bytes(head[8:16], "big")
            elif n == 0:
                n = size - pos
            if n < 8 or kind not in MP4_BOXES:
                return False
            pos += n
    return pos == size


def _ffprobe_ok(path: Path):
    """If ffprobe is installed: only video and audio streams allowed (no attachments or data)."""
    exe = shutil.which("ffprobe")
    if not exe:
        return True, ""
    import json, subprocess
    try:
        out = subprocess.run([exe, "-v", "error", "-show_entries", "stream=codec_type", "-of", "json", str(path)],
                             capture_output=True, text=True, timeout=60, check=True).stdout
        kinds = {s.get("codec_type") for s in json.loads(out).get("streams", [])}
    except Exception:  # noqa: BLE001
        return False, "the file couldn't be read as a video"
    if not kinds:
        return False, "no video or audio was found in the file"
    if not kinds <= {"video", "audio"}:
        return False, f"the file contains more than video and audio ({', '.join(sorted(k or '?' for k in kinds))})"
    return True, ""


def verify_media(path: Path):
    """Stage 2, after downloading into a private folder and before it reaches Downloads.
    Returns None if the file is a clean video/audio file, otherwise the reason it was refused."""
    if path.is_symlink() or not path.is_file():
        return "it isn't a normal file"
    if path.suffix.lower() not in VIDEO_EXTS:
        return f"'{path.suffix}' isn't a video file type"
    if path.stat().st_size < 1024:
        return "the file is empty or too small to be a video"
    with open(path, "rb") as fh:
        head = fh.read(16)
    if head.startswith(EXEC_SIGNATURES):
        return "the file is a program or archive pretending to be a video"
    if not looks_like_media(path):
        return "the file's contents don't match a video format"
    if path.suffix.lower() in {".mp4", ".m4v", ".mov", ".m4a"} and not _mp4_is_clean(path):
        return "the video has extra data hidden inside or after it"
    ok, why = _ffprobe_ok(path)
    if not ok:
        return why
    return None


def keep_only_media(out_dir: Path) -> Path:
    """After a download, keep exactly one real video (or audio) file and delete everything else."""
    files = [p for p in out_dir.iterdir() if p.is_file() and not p.is_symlink()]
    if not files:
        raise RuntimeError("Download finished but no file was produced.")
    keep = max(files, key=lambda p: p.stat().st_size)
    why = verify_media(keep)
    if why:
        shutil.rmtree(out_dir, ignore_errors=True)
        raise RuntimeError(f"Blocked and deleted: {why}.")
    for p in out_dir.iterdir():
        if p != keep:
            if p.is_dir() and not p.is_symlink():
                shutil.rmtree(p, ignore_errors=True)
            else:
                p.unlink(missing_ok=True)
    return keep


app = Flask(__name__, static_folder=None)
app.config["MAX_CONTENT_LENGTH"] = 64 * 1024  # requests are tiny; refuse anything big
jobs = {}  # job_id -> dict(status, percent, speed, eta, title, file, error)


MP3_BITRATES = {"mp3_high": "320k", "mp3_medium": "192k", "mp3_low": "128k"}  # high, medium and low quality MP3


def format_for(quality: str) -> dict:
    """Return yt-dlp options for the chosen quality."""
    if quality in MP3_BITRATES:
        if HAS_FFMPEG:
            return {
                "format": "bestaudio/best",
                "ffmpeg_location": FFMPEG,
                "postprocessors": [{"key": "FFmpegExtractAudio", "preferredcodec": "mp3",
                                    "preferredquality": MP3_BITRATES[quality].rstrip("k")}],
            }
        return {"format": "bestaudio[ext=m4a]/bestaudio/best"}

    h = "" if quality == "best" else f"[height<={int(quality)}]"
    if HAS_FFMPEG:
        # best video + best audio, merged into mp4
        return {"format": f"bv*{h}+ba/b{h}/b", "merge_output_format": "mp4", "ffmpeg_location": FFMPEG}
    # without ffmpeg, only single-file formats (video+audio already together)
    return {"format": f"b{h}[ext=mp4]/b{h}/b"}


# YouTube often blocks one "client" while others still work, so try several in turn.
YT_CLIENT_SETS = [
    None,                              # yt-dlp's own defaults
    ["tv_simply", "web_safari"],
    ["android_vr", "mweb"],
    ["tv", "web_embedded"],
    ["ios", "android"],
]
YT_RETRY_HINTS = ("page needs to be reloaded", "sign in to confirm", "not a bot",
                  "unplayable", "requested format is not available", "http error 403")


def extract_with_fallback(url, opts, download):
    is_yt = any(h in url for h in ("youtube.com", "youtu.be", "youtube-nocookie.com"))
    sets = YT_CLIENT_SETS if is_yt else [None]
    last = None
    for clients in sets:
        o = dict(opts)
        if clients:
            o["extractor_args"] = {"youtube": {"player_client": clients}}
        try:
            with yt_dlp.YoutubeDL(o) as ydl:
                return ydl.extract_info(url, download=download)
        except Exception as e:  # noqa: BLE001
            last = e
            if not any(h in str(e).lower() for h in YT_RETRY_HINTS):
                raise
            print(f"  YouTube blocked client {clients or 'default'}, trying another…")
    msg = str(last)
    if "reloaded" in msg.lower() or "not a bot" in msg.lower():
        msg = ("YouTube is blocking downloads right now. Close this window and start the app "
               "again (it updates itself), and make sure Deno is installed: brew install deno")
    raise RuntimeError(msg)


def run_job(job_id: str, url: str, quality: str):
    job = jobs[job_id]
    out_dir = DOWNLOADS / job_id  # private work folder; nothing reaches Downloads until it's checked
    out_dir.mkdir(mode=0o700, exist_ok=True)

    def hook(d):
        if d["status"] == "downloading":
            total = d.get("total_bytes") or d.get("total_bytes_estimate") or 0
            done = d.get("downloaded_bytes", 0)
            job["percent"] = round(done * 100 / total, 1) if total else None
            job["speed"] = d.get("_speed_str", "").strip()
            job["eta"] = d.get("_eta_str", "").strip()
            job["status"] = "downloading"
        elif d["status"] == "finished":
            job["status"] = "processing"

    opts = {
        "outtmpl": str(out_dir / "%(title).150B.%(ext)s"),
        "progress_hooks": [hook],
        "restrictfilenames": False,
        **VIDEO_ONLY,
        **format_for(quality),
    }
    try:
        job["status"] = "checking"
        pre = extract_with_fallback(url, {k: v for k, v in opts.items() if k != "progress_hooks"}, download=False)
        blocked = check_before_download(pre)
        if blocked:
            raise RuntimeError(blocked)
        job["title"] = pre.get("title") or "video"
        job["status"] = "starting"
        extract_with_fallback(url, opts, download=True)
        f = keep_only_media(out_dir)
        os.chmod(f, 0o644)  # make sure it can never run as a program
        saved = save_to_downloads(f)
        if saved:
            shutil.rmtree(out_dir, ignore_errors=True)
            f = saved
            job["saved_to"] = str(saved)
        job["file"] = str(f)
        job["percent"] = 100
        job["status"] = "done"
    except Exception as e:  # noqa: BLE001
        msg = str(e).replace("\x1b[0;31mERROR:\x1b[0m ", "").replace("ERROR: ", "")
        shutil.rmtree(out_dir, ignore_errors=True)  # nothing half-downloaded or refused is kept
        job["status"] = "error"
        job["error"] = msg[:400]


# ---------------- Only the app's own window may use the downloader ----------------
def _read_key() -> str:
    """The Mac app sends a one-time random key on standard input at each launch (never on the
    command line or in the environment, where other programs could read it)."""
    key = ""
    if not sys.stdin.isatty():
        key = sys.stdin.readline().strip()
    if len(key) < 32 or not all(c.isalnum() or c in "-_" for c in key):
        key = secrets.token_urlsafe(32)
    return key


KEY = _read_key()
COOKIE = "vd_key"


@app.before_request
def only_from_this_mac():
    """Refuse anything that isn't the app's own window: other machines (127.0.0.1 only), other
    websites, DNS-rebinding tricks, and other programs on this Mac (they don't have the key)."""
    port = request.environ.get("SERVER_PORT", "")
    allowed = {f"127.0.0.1:{port}", f"localhost:{port}"}
    if (request.host or "").lower() not in allowed:
        return jsonify(error="Blocked: this page only works from this Mac."), 403
    origin = request.headers.get("Origin")
    if origin and origin.lower() not in {f"http://{h}" for h in allowed}:
        return jsonify(error="Blocked: another website tried to use the downloader."), 403
    if request.path == "/" and request.method == "GET" and "t" in request.args:
        if hmac.compare_digest(request.args.get("t", ""), KEY):
            resp = redirect("/", code=303)
            resp.set_cookie(COOKIE, KEY, httponly=True, samesite="Strict", path="/")
            return resp
        return jsonify(error="Blocked: wrong key."), 403
    if not hmac.compare_digest(request.cookies.get(COOKIE, ""), KEY):
        return jsonify(error="Blocked: open Video Downloader from its app icon."), 403
    if request.method == "POST" and request.path == "/api/convert":
        if request.mimetype != "application/octet-stream":
            return jsonify(error="Bad request."), 400
        request.max_content_length = CONVERT_MAX_BYTES  # a video file, not a small request
    elif request.method == "POST" and not request.is_json:
        return jsonify(error="Bad request."), 400


@app.after_request
def safety_headers(resp):
    resp.headers["X-Frame-Options"] = "DENY"
    resp.headers["X-Content-Type-Options"] = "nosniff"
    resp.headers["Referrer-Policy"] = "no-referrer"
    resp.headers["Cross-Origin-Resource-Policy"] = "same-origin"
    resp.headers["Cache-Control"] = "no-store"
    resp.headers["Content-Security-Policy"] = (
        "default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; "
        "img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; form-action 'self'; "
        "base-uri 'none'; object-src 'none'")
    return resp


@app.get("/")
def index():
    return send_from_directory(BASE, "index.html")


@app.post("/api/info")
def info():
    url = (request.json or {}).get("url", "").strip()
    if not url:
        return jsonify(error="Please paste a URL."), 400
    blocked, warnings = check_url(url)
    if blocked:
        return jsonify(error=blocked), 400
    print(f"Looking up a video on {urlparse(url).hostname}", flush=True)
    try:
        i = extract_with_fallback(url, dict(VIDEO_ONLY), download=False)
        return jsonify(
            warnings=warnings,
            title=i.get("title"),
            duration=i.get("duration"),
            uploader=i.get("uploader") or i.get("channel"),
            site=i.get("extractor_key"),
        )
    except Exception as e:  # noqa: BLE001
        return jsonify(error=str(e).replace("ERROR: ", "")[:400]), 400


@app.post("/api/download")
def start():
    data = request.json or {}
    url = data.get("url", "").strip()
    quality = data.get("quality", "best")
    if not url:
        return jsonify(error="Please paste a URL."), 400
    blocked, warnings = check_url(url)
    if blocked:
        return jsonify(error=blocked), 400
    if warnings and not data.get("confirmed"):
        return jsonify(needs_confirm=True, warnings=warnings), 200
    if quality == "audio":  # older pages
        quality = "mp3_high"
    if quality not in {"best", "1080", "720", "480", "360", *MP3_BITRATES}:
        quality = "best"
    job_id = uuid.uuid4().hex[:12]
    jobs[job_id] = {"status": "starting", "percent": 0, "speed": "", "eta": "", "title": "", "file": None,
                    "saved_to": None, "error": None}
    threading.Thread(target=run_job, args=(job_id, url, quality), daemon=True).start()
    return jsonify(id=job_id)


@app.get("/api/status/<job_id>")
def status(job_id):
    job = jobs.get(job_id)
    if not job:
        return jsonify(error="Unknown job"), 404
    return jsonify({k: v for k, v in job.items() if k != "file"} | {"ready": job["file"] is not None})


@app.get("/api/file/<job_id>")
def file(job_id):
    job = jobs.get(job_id)
    if not job or not job.get("file"):
        return jsonify(error="File not ready"), 404
    p = Path(job["file"])
    return send_file(p, as_attachment=True, download_name=p.name)


@app.post("/api/reveal/<job_id>")
def reveal(job_id):
    """Show a saved video in Finder."""
    job = jobs.get(job_id)
    if not job or not job.get("saved_to") or not Path(job["saved_to"]).exists():
        return jsonify(error="File not found"), 404
    import subprocess
    subprocess.run(["open", "-R", job["saved_to"]], check=False)
    return jsonify(ok=True)


# ---------------- Video to MP3 converter ----------------
CONVERT_MAX_BYTES = 16 * 1024 ** 3  # 16 GB
CONVERT_INPUT_EXTS = {".mp4", ".m4v", ".mov", ".webm", ".mkv", ".avi", ".flv", ".3gp", ".ts", ".mts",
                      ".m2ts", ".wmv", ".mpg", ".mpeg", ".m4a", ".aac", ".wav", ".flac", ".ogg", ".opus"}


def _clean_stem(name: str) -> str:
    stem = Path(name.replace("\\", "/")).name
    stem = Path(stem).stem if "." in stem else stem
    stem = "".join(c for c in stem if c.isprintable() and c not in '/:\\\0').strip().lstrip(".")
    return stem[:150] or "audio"


def _convert_input_ok(path: Path) -> bool:
    """The file's real content must be a known video or audio container (not just its name)."""
    with open(path, "rb") as f:
        h = f.read(16)
    return (
        h[4:8] == b"ftyp" or h[:4] == b"\x1a\x45\xdf\xa3" or h[:3] == b"FLV"
        or h[:3] == b"ID3" or h[:2] in (b"\xff\xfb", b"\xff\xf3", b"\xff\xf2", b"\xff\xf1", b"\xff\xf9")
        or h[:4] in (b"OggS", b"fLaC")
        or (h[:4] == b"RIFF" and h[8:12] in (b"WAVE", b"AVI "))           # wav / avi
        or h[:4] == b"\x30\x26\xb2\x75"                                   # wmv / asf
        or h[:4] in (b"\x00\x00\x01\xba", b"\x00\x00\x01\xb3")            # mpeg
        or h[:1] == b"\x47" or h[4:5] == b"\x47"                           # ts / mts / m2ts
        or h[4:8] in (b"moov", b"mdat", b"wide", b"free")                  # older .mov files
    )


def _media_duration(path: Path) -> float:
    import re
    import subprocess
    r = subprocess.run([FFMPEG, "-nostdin", "-hide_banner", "-protocol_whitelist", "file", "-i", str(path)],
                       capture_output=True, text=True, timeout=60)
    m = re.search(r"Duration: (\d+):(\d+):(\d+(?:\.\d+)?)", r.stderr)
    return int(m[1]) * 3600 + int(m[2]) * 60 + float(m[3]) if m else 0.0


def run_convert(job_id: str, work: Path, src: Path, stem: str, quality: str):
    import subprocess
    job = jobs[job_id]
    try:
        job["status"] = "checking"
        with open(src, "rb") as fh:
            head = fh.read(16)
        if head.startswith(EXEC_SIGNATURES):
            raise RuntimeError("Blocked: this file is a program or archive pretending to be a video.")
        if not _convert_input_ok(src):
            raise RuntimeError("This doesn't look like a video or audio file.")
        duration = _media_duration(src)
        out = work / "converted.mp3"
        job["status"] = "converting"
        # Local files only (no network, even if the file asks for it), the first sound track only,
        # nothing else from the original (no pictures, subtitles or tags).
        cmd = [FFMPEG, "-nostdin", "-hide_banner", "-loglevel", "error", "-protocol_whitelist", "file,pipe",
               "-i", str(src), "-map", "0:a:0", "-vn", "-sn", "-dn", "-map_metadata", "-1", "-map_chapters", "-1",
               "-c:a", "libmp3lame", "-b:a", MP3_BITRATES[quality], "-id3v2_version", "3",
               "-progress", "pipe:1", "-nostats", "-y", str(out)]
        p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        for line in p.stdout:
            if line.startswith("out_time_us=") and duration > 0:
                try:
                    job["percent"] = max(0, min(99, int(int(line.split("=", 1)[1]) / 1e6 / duration * 100)))
                except ValueError:
                    pass
        err = p.stderr.read()
        if p.wait() != 0:
            if "matches no streams" in err:
                raise RuntimeError("This video has no sound to convert.")
            raise RuntimeError("Couldn't convert this file: " + (err.strip().splitlines() or ["unknown error"])[-1][:200])
        why = verify_media(out)
        if why:
            raise RuntimeError(f"Blocked and deleted: {why}.")
        final = work / f"{stem}.mp3"
        out.rename(final)
        os.chmod(final, 0o644)
        saved = save_to_downloads(final)
        if not saved:
            raise RuntimeError(f"Couldn't save the MP3 to {SAVE_DIR}.")
        job["saved_to"] = job["file"] = str(saved)
        job["percent"] = 100
        job["status"] = "done"
    except Exception as e:  # noqa: BLE001
        job["status"] = "error"
        job["error"] = str(e)[:400]
    finally:
        shutil.rmtree(work, ignore_errors=True)  # the uploaded copy is never kept


@app.post("/api/convert")
def convert():
    """Receives a video file from the window (sent as-is, not as a form) and turns it into an MP3
    in Downloads. The copy it works on is deleted afterwards; the original file isn't touched."""
    if not HAS_FFMPEG:
        return jsonify(error="The converter isn't ready: ffmpeg is missing. Choose View > Restart Downloader."), 503
    quality = request.args.get("quality", "mp3_high")
    if quality not in MP3_BITRATES:
        quality = "mp3_high"
    from urllib.parse import unquote
    name = unquote(request.headers.get("X-File-Name", ""))[:300]
    ext = Path(name).suffix.lower()
    if ext not in CONVERT_INPUT_EXTS:
        return jsonify(error="Choose a video file (for example .mp4, .mov, .mkv, .webm or .avi)."), 400
    job_id = uuid.uuid4().hex[:12]
    work = DOWNLOADS / f"convert-{job_id}"
    work.mkdir(parents=True, exist_ok=False)
    src = work / f"input{ext}"
    size = 0
    try:
        with open(src, "wb") as fh:
            while True:
                chunk = request.stream.read(1024 * 1024)
                if not chunk:
                    break
                size += len(chunk)
                if size > CONVERT_MAX_BYTES:
                    raise ValueError("too big")
                fh.write(chunk)
    except Exception:  # noqa: BLE001
        shutil.rmtree(work, ignore_errors=True)
        return jsonify(error="Couldn't read that file (it may be bigger than 16 GB)."), 400
    if size < 1024:
        shutil.rmtree(work, ignore_errors=True)
        return jsonify(error="That file is empty or too small to be a video."), 400
    jobs[job_id] = {"status": "starting", "percent": 0, "speed": "", "eta": "", "title": _clean_stem(name),
                    "file": None, "saved_to": None, "error": None}
    threading.Thread(target=run_convert, args=(job_id, work, src, _clean_stem(name), quality), daemon=True).start()
    return jsonify(id=job_id)


@app.get("/api/env")
def env():
    return jsonify(ffmpeg=HAS_FFMPEG, ytdlp=yt_dlp.version.__version__, folder=str(SAVE_DIR))


def free_port(start=5050):
    """Find a free port (macOS AirPlay already uses 5000)."""
    for port in range(start, start + 50):
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            try:
                s.bind(("127.0.0.1", port))
                return port
            except OSError:
                continue
    raise SystemExit("No free port found between 5050 and 5099.")


if __name__ == "__main__":
    import webbrowser
    port = int(os.environ.get("PORT") or free_port())
    url = f"http://127.0.0.1:{port}"
    print(f"\n  Video Downloader running →  {url}\n  (Keep this window open. Close it to stop.)\n")
    open_url = f"{url}/?t={KEY}"  # the key is never printed; the browser gets it directly
    if not HAS_FFMPEG:
        print("  Note: ffmpeg not found - HD quality and MP3 need ffmpeg. Basic downloads still work.\n")
    import logging
    logging.getLogger("werkzeug").setLevel(logging.ERROR)  # hide the status-poll spam
    if not os.environ.get("VD_NO_BROWSER"):  # the Mac app shows the page in its own window
        threading.Timer(1.5, lambda: webbrowser.open(open_url)).start()
    app.run(host="127.0.0.1", port=port, debug=False)
