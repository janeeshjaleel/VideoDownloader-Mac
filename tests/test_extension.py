"""Checks the browser extension's video offer in a real Chrome (headless), using only the Python
standard library and the chromedriver that GitHub's Mac machines include.

The offer script is pure page code (no chrome.* calls), so it is loaded into local test pages:
  - a large playing video  -> the offer appears, and Download hands the page to the app
  - a tiny playing video   -> no offer (ads, previews)
  - the close button       -> the offer goes away
Prints PASS/FAIL lines; exits 1 on any failure."""
import http.server, json, os, shutil, socket, subprocess, sys, tempfile, threading, time, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
EXT = os.path.join(os.path.dirname(HERE), "extension")
fails = 0

def report(ok, text):
    global fails
    print(("PASS " if ok else "FAIL ") + text, flush=True)
    fails += 0 if ok else 1

def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); p = s.getsockname()[1]; s.close(); return p

def page(w, h):
    return f"""<!doctype html><title>t</title><body style="margin:0">
<canvas id=c width=640 height=360 style="display:none"></canvas>
<video id=v muted autoplay playsinline style="width:{w}px;height:{h}px"></video>
<script>
const c=document.getElementById('c'),x=c.getContext('2d');let n=0;
setInterval(()=>{{x.fillStyle='hsl('+(n++%360)+',70%,50%)';x.fillRect(0,0,640,360);}},40);
const v=document.getElementById('v'); v.srcObject=c.captureStream(25); v.play();
window.__handoff=[]; HTMLAnchorElement.prototype.click=function(){{window.__handoff.push(this.href);}};
</script><script src="/offer.js"></script></body>"""

def main():
    root = tempfile.mkdtemp()
    src = open(os.path.join(EXT, "offer.js"), encoding="utf-8").read()
    # The real script runs only on https pages; the local test server is http.
    src = src.replace('!location.href.startsWith("https://")', "false", 1)
    open(os.path.join(root, "offer.js"), "w").write(src)
    open(os.path.join(root, "big.html"), "w").write(page(800, 450))
    open(os.path.join(root, "small.html"), "w").write(page(120, 70))

    web = free_port()
    handler = lambda *a, **k: http.server.SimpleHTTPRequestHandler(*a, directory=root, **k)
    httpd = http.server.ThreadingHTTPServer(("127.0.0.1", web), handler)
    threading.Thread(target=httpd.serve_forever, daemon=True).start()

    drv_dir = os.environ.get("CHROMEWEBDRIVER", "")
    drv = os.path.join(drv_dir, "chromedriver") if drv_dir else shutil.which("chromedriver")
    if not drv or not os.path.exists(drv):
        print("NOTE chromedriver not found: browser extension page checks skipped"); return 0
    dp = free_port()
    proc = subprocess.Popen([drv, f"--port={dp}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    base = f"http://127.0.0.1:{dp}"

    def call(method, path, body=None):
        req = urllib.request.Request(base + path, method=method,
                                     data=None if body is None else json.dumps(body).encode(),
                                     headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=60) as r:
            return json.loads(r.read() or b"{}").get("value")

    for _ in range(50):
        try: call("GET", "/status"); break
        except Exception: time.sleep(0.2)
    try:
        sid = call("POST", "/session", {"capabilities": {"alwaysMatch": {"browserName": "chrome",
              "goog:chromeOptions": {"args": ["--headless=new", "--window-size=1280,900",
                                              "--autoplay-policy=no-user-gesture-required"]}}}})["sessionId"]
        S = f"/session/{sid}"
        js = lambda script: call("POST", S + "/execute/sync", {"script": script, "args": []})
        HOST = 'return document.querySelector(\'div[style*="2147483647"]\')'

        call("POST", S + "/url", {"url": f"http://127.0.0.1:{web}/small.html"}); time.sleep(5.5)
        report(js(HOST) is None, "extension: no offer for a tiny video (ads and previews)")

        call("POST", S + "/url", {"url": f"http://127.0.0.1:{web}/big.html"}); time.sleep(5.5)
        report(js(HOST) is not None, "extension: offer appears when a real video plays")
        r = js(HOST.replace("return ", "const h=") + "; const b=h.getBoundingClientRect(); return [b.left,b.top,b.width,b.height]")
        # Download is the gradient button left of the close button. The box is a closed shadow root,
        # so find the button by clicking leftward from the close button until the hand-off happens
        # (clicks on the label do nothing).
        y = int(r[1] + r[3] / 2)
        for dx in range(60, int(r[2]) - 10, 8):
            call("POST", S + "/actions", {"actions": [{"type": "pointer", "id": "m", "parameters": {"pointerType": "mouse"},
                  "actions": [{"type": "pointerMove", "x": int(r[0] + r[2] - dx), "y": y, "origin": "viewport"},
                              {"type": "pointerDown", "button": 0}, {"type": "pointerUp", "button": 0}]}]})
            time.sleep(0.3)
            if js("return window.__handoff.length") or js(HOST) is None:
                break
        sent = js("return window.__handoff")
        want = "videodownloader://download?url=" + urllib.parse.quote(f"http://127.0.0.1:{web}/big.html", safe="")
        report(sent == [want], f"extension: Download hands this page to the app ({sent})")
        report(js(HOST) is None, "extension: offer closes after Download")

        call("POST", S + "/url", {"url": f"http://127.0.0.1:{web}/big.html?again"}); time.sleep(5.5)
        r = js(HOST.replace("return ", "const h=") + "; if(!h) return null; const b=h.getBoundingClientRect(); return [b.left,b.top,b.width,b.height]")
        if r:
            call("POST", S + "/actions", {"actions": [{"type": "pointer", "id": "m", "parameters": {"pointerType": "mouse"},
                  "actions": [{"type": "pointerMove", "x": int(r[0] + r[2] - 24), "y": int(r[1] + r[3] / 2), "origin": "viewport"},
                              {"type": "pointerDown", "button": 0}, {"type": "pointerUp", "button": 0}]}]})
            time.sleep(1)
        report(r is not None and js(HOST) is None and js("return window.__handoff") == [],
               "extension: the close button hides the offer and sends nothing")
        call("DELETE", S)
    except Exception as e:
        report(False, f"extension page checks couldn't run: {e}")
    finally:
        proc.terminate(); httpd.shutdown(); shutil.rmtree(root, ignore_errors=True)
    return 1 if fails else 0

import urllib.parse
if __name__ == "__main__":
    sys.exit(main())
