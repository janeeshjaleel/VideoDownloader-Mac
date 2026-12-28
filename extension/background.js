// Toolbar button: send the page you're on to the Video Downloader app (any site, only when clicked).
// Chrome asks "Open Video Downloader?" the first time; the app then waits for you to press Download.
chrome.action.onClicked.addListener((tab) => {
  if (!tab || !tab.id || !tab.url || !tab.url.startsWith("https://")) return;
  chrome.tabs.update(tab.id, { url: "videodownloader://download?url=" + encodeURIComponent(tab.url) });
});
