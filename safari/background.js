// Safari: hand a page address to the Video Downloader app through the extension's own small
// helper (no prompt), and fall back to the videodownloader:// link if the helper can't.
const api = typeof browser !== "undefined" ? browser : chrome;

async function handOff(tab, pageUrl) {
  if (!pageUrl || !pageUrl.startsWith("https://")) return;
  try {
    const r = await api.runtime.sendNativeMessage("com.janeeshjaleel.videodownloader", { download: pageUrl });
    if (r && r.opened) return;
  } catch (e) { /* fall back below */ }
  if (tab && tab.id) api.tabs.update(tab.id, { url: "videodownloader://download?url=" + encodeURIComponent(pageUrl) });
}

// Toolbar button: any site, only when clicked.
api.action.onClicked.addListener((tab) => handOff(tab, tab && tab.url));

// The Download button in the small box on video sites.
api.runtime.onMessage.addListener((msg, sender) => {
  if (msg && typeof msg.download === "string" && sender.tab && msg.download === sender.tab.url) handOff(sender.tab, msg.download);
});
