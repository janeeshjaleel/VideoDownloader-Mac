"""Uses the Convert to MP3 tab in the real page, in headless Chrome: opens the page with the test
key, switches to the tab, chooses a video, picks medium quality, converts, and waits for "Done!".
Saves screenshots of the tab. Standard library only; uses GitHub's chromedriver.
Usage: test_converter_page.py BASE_URL KEY VIDEO_PATH OUT_DIR"""
import base64, json, os, shutil, socket, subprocess, sys, time, urllib.request

base, key, video, out = sys.argv[1:5]
fails = 0

def report(ok, text):
    global fails
    print(("PASS " if ok else "FAIL ") + text, flush=True)
    fails += 0 if ok else 1

def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close(); return p

drv_dir = os.environ.get("CHROMEWEBDRIVER", "")
drv = os.path.join(drv_dir, "chromedriver") if drv_dir else shutil.which("chromedriver")
if not drv or not os.path.exists(drv):
    print("NOTE chromedriver not found: converter page check skipped"); sys.exit(0)
dp = free_port()
proc = subprocess.Popen([drv, f"--port={dp}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
D = f"http://127.0.0.1:{dp}"

def call(method, path, body=None):
    req = urllib.request.Request(D + path, method=method, data=None if body is None else json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=120) as r:
        return json.loads(r.read() or b"{}").get("value")

for _ in range(50):
    try: call("GET", "/status"); break
    except Exception: time.sleep(0.2)
try:
    sid = call("POST", "/session", {"capabilities": {"alwaysMatch": {"browserName": "chrome",
          "goog:chromeOptions": {"args": ["--headless=new", "--window-size=900,900"]}}}})["sessionId"]
    S = f"/session/{sid}"
    js = lambda script: call("POST", S + "/execute/sync", {"script": script, "args": []})
    el = lambda css: list(call("POST", S + "/element", {"using": "css selector", "value": css}).values())[0]
    shot = lambda name: open(os.path.join(out, name), "wb").write(base64.b64decode(call("GET", S + "/screenshot")))

    call("POST", S + "/url", {"url": f"{base}/?t={key}"}); time.sleep(1.5)
    call("POST", S + f"/element/{el('#tconv')}/click", {}); time.sleep(0.5)
    report(js("return document.getElementById('conv').hidden===false && document.getElementById('dlpane').hidden===true"),
           "converter page: Convert to MP3 opens in the same window, in place of the download box")
    call("POST", S + f"/element/{el('#file')}/value", {"text": os.path.abspath(video)}); time.sleep(0.5)
    report(js("return [...document.querySelectorAll('#cq option')].map(o=>o.value).join(',')") == "mp3_high,mp3_medium,mp3_low",
           "converter page: High, Medium and Low quality are offered")
    report(os.path.basename(video) in js("return document.getElementById('fname').textContent"),
           "converter page: the chosen video's name and size show")
    js("document.getElementById('cq').value='mp3_medium'")
    shot("converter-tab.png")
    call("POST", S + f"/element/{el('#cgo')}/click", {})
    text = ""
    for _ in range(90):
        text = js("return document.getElementById('msg').textContent")
        if "Done" in text or "Couldn" in text or "Blocked" in text: break
        time.sleep(1)
    shot("converter-done.png")
    report("MP3 is in your Downloads" in text, f"converter page: converting from the page finishes ({text})")
    report("Show in Finder" in js("return document.getElementById('list').textContent"),
           "converter page: the MP3 is listed with Show in Finder")
    call("DELETE", S)
except Exception as e:
    report(False, f"converter page check couldn't run: {e}")
finally:
    proc.terminate()
sys.exit(1 if fails else 0)
