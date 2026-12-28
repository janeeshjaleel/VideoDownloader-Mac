// Video Downloader for Mac, by Janeesh Jaleel (github.com/janeeshjaleel).
// The app's own window: it runs Resources/app/start.sh (the old "Start Video Downloader.command"
// setup), shows its progress, then shows the downloader inside the window (no browser tab).
// Quitting the app stops the downloader.
import AppKit
import WebKit
import SafariServices
import UniformTypeIdentifiers

@main
struct VideoDownloaderMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
        _ = delegate
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    private var window: NSWindow!
    private let statusLabel = NSTextField(wrappingLabelWithString: "Starting Video Downloader…")
    private var restartButton: NSButton!
    private var detailsButton: NSButton!
    private var spinner: NSProgressIndicator!
    private var splash: NSStackView!
    private var showingLog = false
    private var logScroll: NSScrollView!
    private var logView: NSTextView!
    private var webView: WKWebView!
    private var process: Process?
    private var serverURL: URL?
    private var output = ""
    private var quitting = false
    private var loadTries = 0
    // A video link sent by the browser extension, waiting until the page is ready.
    private var pendingLink: String?
    // A new random key at every launch, so only this window can use the downloader.
    private var key = ""

    // Window colour, matching the page (index.html): night-blue in Dark mode, soft white in Light
    // mode. It follows the Mac's appearance, including Auto (by time of day).
    private let night = NSColor(name: "VDBackground") { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(calibratedRed: 0.043, green: 0.055, blue: 0.098, alpha: 1)
            : NSColor(calibratedRed: 0.957, green: 0.961, blue: 0.984, alpha: 1)
    }

    private let dataDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Video Downloader", isDirectory: true)
    }()
    private let downloadsDir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]

    func applicationWillFinishLaunching(_ notification: Notification) {
        // The browser extension opens videodownloader://download?url=<page> (registered in Info.plist).
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleGetURL(_:withReply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
    }

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let link = AppDelegate.videoLink(from: text) else { return }
        pendingLink = link
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        deliverPendingLink()
    }

    /// Accepts only videodownloader://download?url=https://… and returns the https page address.
    /// The link is only placed in the box: nothing downloads until you press Download.
    static func videoLink(from text: String) -> String? {
        guard text.count <= 4096, let c = URLComponents(string: text),
              c.scheme?.lowercased() == "videodownloader", c.host?.lowercased() == "download",
              let value = c.queryItems?.first(where: { $0.name == "url" })?.value,
              value.count <= 2048, let page = URL(string: value),
              page.scheme?.lowercased() == "https", let host = page.host, !host.isEmpty,
              page.user == nil, page.password == nil,
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0 == " " })
        else { return nil }
        return page.absoluteString
    }

    private func deliverPendingLink() {
        guard let link = pendingLink, serverURL != nil, webView != nil, !webView.isLoading,
              isOwnPage(webView.url),
              let data = try? JSONSerialization.data(withJSONObject: [link]),
              let json = String(data: data, encoding: .utf8) else { return }
        pendingLink = nil
        // JSON-encoded, so the address can never run as code in the page.
        webView.evaluateJavaScript("window.vdPrefill && window.vdPrefill(\(json)[0])")
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        deliverPendingLink()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildWindow()
        startServer()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        quitting = true
        stopServer()
    }

    // MARK: - Running the downloader

    private func startServer() {
        guard let appDir = Bundle.main.resourceURL?.appendingPathComponent("app", isDirectory: true) else {
            setStatus("The app is damaged: its files are missing. Download it again.", busy: false)
            return
        }
        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        serverURL = nil
        output = ""
        logView.string = ""
        let firstRun = !FileManager.default.fileExists(atPath: dataDir.appendingPathComponent(".venv").path)
        setStatus(firstRun ? "Setting up Video Downloader… This first start takes about a minute."
                           : "Starting Video Downloader…", busy: true)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [appDir.appendingPathComponent("start.sh").path]
        p.currentDirectoryURL = dataDir
        var env = ProcessInfo.processInfo.environment
        env["VD_APP_DIR"] = appDir.path
        env["VD_DATA_DIR"] = dataDir.path
        env["VD_SAVE_DIR"] = downloadsDir.path
        env["VD_NO_BROWSER"] = "1" // the page shows in this window, not in a browser
        env["PYTHONUNBUFFERED"] = "1"
        p.environment = env

        key = AppDelegate.randomKey()
        let input = Pipe()
        p.standardInput = input
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.handleOutput(text) }
        }
        p.terminationHandler = { [weak self] proc in
            let code = proc.terminationStatus
            Task { @MainActor in self?.serverStopped(code) }
        }
        do {
            try p.run()
            process = p
            // The key goes on standard input, never on the command line or in the environment.
            input.fileHandleForWriting.write(Data((key + "\n").utf8))
            try? input.fileHandleForWriting.close()
        } catch {
            setStatus("Video Downloader couldn't start: \(error.localizedDescription)", busy: false)
        }
    }

    private func stopServer() {
        guard let p = process, p.isRunning else { return }
        // Stop anything the setup started too (pip, brew), then the downloader itself.
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-TERM", "-P", String(p.processIdentifier)]
        try? pkill.run()
        pkill.waitUntilExit()
        p.terminate()
        let deadline = Date().addingTimeInterval(3)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
    }

    private func handleOutput(_ text: String) {
        let clean = text.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
        output += clean
        logView.textStorage?.append(NSAttributedString(string: clean, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        logView.scrollToEndOfDocument(nil)

        if serverURL == nil,
           let range = output.range(of: "http://127\\.0\\.0\\.1:[0-9]+", options: .regularExpression),
           let url = URL(string: String(output[range])) {
            serverURL = url
            loadTries = 0
            webView.load(URLRequest(url: startURL(url)))
            showPage(true)
        }
    }

    private func serverStopped(_ code: Int32) {
        process = nil
        if quitting { return }
        serverURL = nil
        // Show the last useful line of the setup messages as the reason, e.g. "needs Python 3.10".
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let reason = lines.last(where: { $0.contains("needs") || $0.contains("Couldn't") || $0.contains("Install") }) ?? lines.last ?? ""
        setStatus("Video Downloader stopped." + (reason.isEmpty ? "" : "\n\(reason)"), busy: false)
    }

    // MARK: - The page inside the window

    private func isOwnPage(_ url: URL?) -> Bool {
        guard let url, let own = serverURL else { return false }
        return url.scheme == "http" && url.host == own.host && url.port == own.port
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let url = navigationAction.request.url
        if isOwnPage(url) || url?.scheme == "about" || navigationAction.targetFrame?.isMainFrame == false {
            decisionHandler(.allow)
            return
        }
        // Anything else (a link to another site) opens in the browser, never inside the app.
        if let url, ["http", "https"].contains(url.scheme ?? ""), navigationAction.navigationType == .linkActivated {
            NSWorkspace.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        // A video sent as a file (only if it couldn't be saved to Downloads directly) is downloaded.
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
                  completionHandler: @escaping @MainActor @Sendable (URL?) -> Void) {
        let name = (suggestedFilename as NSString).lastPathComponent
        var dest = downloadsDir.appendingPathComponent(name.isEmpty ? "video" : name)
        let base = dest.deletingPathExtension().lastPathComponent
        let ext = dest.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = downloadsDir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        completionHandler(dest)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // Pop-up links open in the browser instead of a new window.
        if let url = navigationAction.request.url, ["http", "https"].contains(url.scheme ?? ""), !isOwnPage(url) {
            NSWorkspace.shared.open(url)
        }
        return nil
    }

    // "Choose a video" in Convert to MP3: a normal Mac file picker, video and audio files only.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a video to convert to MP3"
        panel.prompt = "Choose"
        let exts = ["mp4", "m4v", "mov", "webm", "mkv", "avi", "flv", "3gp", "ts", "mts", "m2ts", "wmv",
                    "mpg", "mpeg", "m4a", "aac", "wav", "flac", "ogg", "opus"]
        panel.allowedContentTypes = [.movie, .audiovisualContent, .audio] + exts.compactMap { UTType(filenameExtension: $0) }
        panel.directoryURL = downloadsDir
        panel.beginSheetModal(for: window) { result in
            completionHandler(result == .OK ? panel.urls : nil)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable () -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.runModal()
        completionHandler()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // The page can be a moment behind the "running" line: try again for up to 15 seconds.
        guard let url = serverURL, loadTries < 30 else { return }
        loadTries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.serverURL == url else { return }
            self.webView.load(URLRequest(url: self.startURL(url)))
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if let url = serverURL { webView.load(URLRequest(url: startURL(url))) }
    }

    private func startURL(_ base: URL) -> URL {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.path = "/"
        c.queryItems = [URLQueryItem(name: "t", value: key)]
        return c.url!
    }

    private static func randomKey() -> String {
        var rng = SystemRandomNumberGenerator() // cryptographically secure on macOS
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &rng)) }.joined()
    }

    // MARK: - Buttons

    @objc private func showConverter(_ sender: Any?) {
        window.makeKeyAndOrderFront(nil)
        webView.evaluateJavaScript("window.vdShowConverter && window.vdShowConverter()")
    }

    @objc private func openDownloads(_ sender: Any?) {
        NSWorkspace.shared.open(downloadsDir)
    }

    /// Copies the browser extension to a folder that stays put (Chrome, Edge and Brave load it from
    /// there), shows it in Finder and explains the three steps to add it.
    @objc private func addBrowserExtension(_ sender: Any?) {
        guard let source = Bundle.main.resourceURL?.appendingPathComponent("extension", isDirectory: true) else { return }
        let target = dataDir.appendingPathComponent("Browser Extension", isDirectory: true)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.copyItem(at: source, to: target)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn't copy the browser extension."
            alert.informativeText = error.localizedDescription
            alert.runModal()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([target])
        let alert = NSAlert()
        alert.messageText = "Add the extension to Chrome, Edge or Brave"
        alert.informativeText = """
        The Browser Extension folder is now open in Finder.

        1. In your browser, open the Extensions page (chrome://extensions, edge://extensions or brave://extensions).
        2. Turn on Developer mode.
        3. Click Load unpacked and choose the Browser Extension folder.

        When you play a video, a small box offers to download it here. You can also click the extension's icon on any page. The first time, your browser asks to open Video Downloader: choose Open.
        """
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// Opens Safari's Extensions settings at Video Downloader and explains the steps. The extension
    /// isn't signed by Apple, so Safari needs "Allow Unsigned Extensions" (it resets when Safari quits).
    @objc private func openSafariExtension(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Turn on the Safari extension"
        alert.informativeText = """
        This extension isn't signed by Apple yet, so Safari needs one setting first:

        1. In Safari, choose Safari > Settings > Advanced and tick "Show features for web developers".
        2. In the Develop menu, choose Allow Unsigned Extensions and enter your Mac password.
        3. In Safari > Settings > Extensions, tick Video Downloader, then allow it on the video sites you use.

        Safari turns step 2 off each time it quits, so do step 2 again after reopening Safari.
        """
        alert.addButton(withTitle: "Open Safari Settings")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        SFSafariApplication.showPreferencesForExtension(withIdentifier: "com.janeeshjaleel.videodownloader.safari") { error in
            if error != nil {
                DispatchQueue.main.async {
                    if let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") {
                        NSWorkspace.shared.openApplication(at: safari, configuration: NSWorkspace.OpenConfiguration())
                    }
                }
            }
        }
    }

    @objc private func restart(_ sender: Any?) {
        stopServer()
        startServer()
    }

    @objc private func toggleDetails(_ sender: Any?) {
        showingLog.toggle()
        refreshViews()
    }

    // MARK: - Window and menu

    /// The start screen: icon, one line and a spinner while starting; a reason and two buttons if it stops.
    private func setStatus(_ text: String, busy: Bool) {
        statusLabel.stringValue = text
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        spinner.isHidden = !busy
        restartButton.isHidden = busy
        detailsButton.isHidden = busy
        refreshViews()
    }

    private func showPage(_ show: Bool) { refreshViews() }

    private func refreshViews() {
        let pageReady = serverURL != nil
        logScroll.isHidden = !showingLog
        webView.isHidden = showingLog || !pageReady
        splash.isHidden = showingLog || pageReady
        detailsButton.title = showingLog ? "Hide Details" : "Show Details"
    }

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 720),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "Video Downloader"
        window.minSize = NSSize(width: 640, height: 560)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.backgroundColor = night
        window.setFrameAutosaveName("VideoDownloaderWindow")

        // Start screen
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 96).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 96).isActive = true
        statusLabel.font = NSFont.systemFont(ofSize: 15, weight: .medium)
        statusLabel.textColor = .labelColor
        statusLabel.alignment = .center
        statusLabel.preferredMaxLayoutWidth = 460
        spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isIndeterminate = true
        restartButton = NSButton(title: "Start Again", target: self, action: #selector(restart(_:)))
        restartButton.keyEquivalent = "\r"
        detailsButton = NSButton(title: "Show Details", target: self, action: #selector(toggleDetails(_:)))
        let buttons = NSStackView(views: [detailsButton, restartButton])
        buttons.spacing = 10
        splash = NSStackView(views: [icon, statusLabel, spinner, buttons])
        splash.orientation = .vertical
        splash.alignment = .centerX
        splash.spacing = 18
        splash.translatesAutoresizingMaskIntoConstraints = false

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.underPageBackgroundColor = night
        webView.translatesAutoresizingMaskIntoConstraints = false

        // Setup messages: hidden unless you choose Show Details
        logScroll = NSTextView.scrollableTextView()
        logView = logScroll.documentView as? NSTextView
        logView.isEditable = false
        logView.backgroundColor = night
        logView.textContainerInset = NSSize(width: 14, height: 34)
        logScroll.backgroundColor = night
        logScroll.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        for v in [webView!, logScroll!, splash!] as [NSView] { content.addSubview(v) }
        for v in [webView!, logScroll!] as [NSView] {
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                v.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor),
                v.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            splash.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            splash.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            splash.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -80),
        ])
        window.contentView = content
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Video Downloader",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Video Downloader", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Video Downloader", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        // Cut, Copy and Paste make ⌘X, ⌘C and ⌘V work in the link box.
        let editItem = NSMenuItem()
        main.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        let viewItem = NSMenuItem()
        main.addItem(viewItem)
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(withTitle: "Open Downloads Folder", action: #selector(openDownloads(_:)), keyEquivalent: "d").target = self
        viewMenu.addItem(withTitle: "Convert Video to MP3", action: #selector(showConverter(_:)), keyEquivalent: "").target = self
        viewMenu.addItem(withTitle: "Show or Hide Setup Details", action: #selector(toggleDetails(_:)), keyEquivalent: "l").target = self
        viewMenu.addItem(withTitle: "Restart Downloader", action: #selector(restart(_:)), keyEquivalent: "r").target = self
        viewMenu.addItem(NSMenuItem.separator())
        viewMenu.addItem(withTitle: "Add Chrome, Edge or Brave Extension…", action: #selector(addBrowserExtension(_:)), keyEquivalent: "").target = self
        viewMenu.addItem(withTitle: "Turn On Safari Extension…", action: #selector(openSafariExtension(_:)), keyEquivalent: "").target = self
        viewItem.submenu = viewMenu

        let windowItem = NSMenuItem()
        main.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        NSApp.mainMenu = main
    }
}
