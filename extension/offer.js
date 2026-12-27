// On well-known video sites: when a video starts playing, show a small offer in the corner to
// download it with the Video Downloader app. Nothing is sent anywhere unless you click Download;
// then this page's address is handed to the app, which checks it and waits for your OK.
(() => {
  if (window.top !== window || !location.href.startsWith("https://")) return;
  let shownFor = "";
  let host = null;
  let timer = 0;

  function hide() { if (host) { host.remove(); host = null; } }

  function show() {
    if (shownFor === location.href) return;   // once per video page
    shownFor = location.href;
    hide();
    host = document.createElement("div");
    host.style.cssText = "position:fixed;right:20px;bottom:20px;z-index:2147483647";
    const root = host.attachShadow({ mode: "closed" });
    root.innerHTML = `
      <style>
        .box{font:14px -apple-system,BlinkMacSystemFont,sans-serif;display:flex;align-items:center;gap:10px;
             padding:12px 14px;border-radius:16px;background:#0b0e19;color:#eef3ff;
             box-shadow:0 12px 40px rgba(0,0,0,.35);border:1px solid rgba(255,255,255,.12)}
        @media (prefers-color-scheme: light){.box{background:#fff;color:#161a2e;border-color:rgba(22,26,46,.12)}}
        b{font-weight:600} button{font:inherit;border:0;border-radius:10px;padding:8px 12px;cursor:pointer}
        .go{background:linear-gradient(90deg,#ff3d7f,#8b5cff);color:#fff;font-weight:600}
        .no{background:transparent;color:inherit;opacity:.7}
      </style>
      <div class="box" role="dialog" aria-label="Download this video">
        <span>Download this video with <b>Video Downloader</b>?</span>
        <button class="go" type="button">Download</button>
        <button class="no" type="button" aria-label="No thanks">✕</button>
      </div>`;
    root.querySelector(".go").addEventListener("click", () => {
      // Safari's version passes the address to its background script, which hands it to the app.
      const api = typeof browser !== "undefined" ? browser : null;
      if (api && api.runtime && api.runtime.id && /Safari\//.test(navigator.userAgent) && !/Chrom/.test(navigator.userAgent)) {
        api.runtime.sendMessage({ download: location.href });
      } else {
        const a = document.createElement("a");
        a.href = "videodownloader://download?url=" + encodeURIComponent(location.href);
        a.rel = "noopener";
        a.click();
      }
      hide();
    });
    root.querySelector(".no").addEventListener("click", hide);
    document.documentElement.appendChild(host);
    clearTimeout(timer);
    timer = setTimeout(hide, 12000);
  }

  // A real video that has played for a couple of seconds counts (not ads in tiny frames or
  // muted previews on hover). Checked every 1.5 seconds, so videos that started before this
  // script loaded count too.
  function bigVideoPlaying() {
    for (const v of document.querySelectorAll("video")) {
      if (v.paused || v.ended || v.readyState < 3 || v.currentTime < 1.5) continue;
      const r = v.getBoundingClientRect();
      if (r.width >= 320 && r.height >= 180) return true;
    }
    return false;
  }

  // Sites like YouTube change pages without reloading: allow a new offer on each new video page.
  let last = location.href;
  setInterval(() => {
    if (location.href !== last) { last = location.href; hide(); }
    if (shownFor !== location.href && bigVideoPlaying()) show();
  }, 1500);
})();
