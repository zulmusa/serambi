// Serambi — a standalone macOS wrapper around the local panel.
//
// A real .app: own Dock icon, own window, own menu bar. No Chrome, no tabs, no
// address bar. If the panel is not running it starts it, so double-clicking the
// icon is always enough.
//
// The address is not baked in. It comes from (in order) the "Set Server
// Address…" menu item, the SERAMBI_URL environment variable, or loopback on the
// default port — so the same build works for a local panel or one reached over
// a tailnet.
import Cocoa
import WebKit

private let kDefaultBase = "http://127.0.0.1:8791"

private func configuredBase() -> String {
    if let s = UserDefaults.standard.string(forKey: "SerambiBaseURL"),
       !s.trimmingCharacters(in: .whitespaces).isEmpty {
        return s.hasSuffix("/") ? String(s.dropLast()) : s
    }
    if let e = ProcessInfo.processInfo.environment["SERAMBI_URL"], !e.isEmpty {
        return e.hasSuffix("/") ? String(e.dropLast()) : e
    }
    return kDefaultBase
}

/// Where the panel's launcher lives, if this is a local install. Remote setups
/// have no launcher here and do not need one.
private func findLauncher() -> String? {
    let fm = FileManager.default
    var candidates: [String] = []
    if let s = UserDefaults.standard.string(forKey: "SerambiLauncher") { candidates.append(s) }
    if let e = ProcessInfo.processInfo.environment["SERAMBI_LAUNCHER"] { candidates.append(e) }
    if let h = ProcessInfo.processInfo.environment["SERAMBI_HOME"] {
        candidates.append(h + "/bin/serambi")
    }
    candidates.append(NSHomeDirectory() + "/serambi/bin/serambi")
    candidates.append(NSHomeDirectory() + "/.local/bin/serambi")
    return candidates.first { fm.isExecutableFile(atPath: $0) }
}

final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate {
    var window: NSWindow!
    var web: WKWebView!
    var status: NSTextField!

    private var base: String { configuredBase() }
    private var home: String { base + "/" }
    private var health: String { base + "/api/health" }
    private var isLoopback: Bool {
        guard let h = URL(string: base)?.host else { return false }
        return h == "127.0.0.1" || h == "localhost" || h == "::1"
    }

    // MARK: lifecycle
    func applicationDidFinishLaunching(_ note: Notification) {
        buildMenu()

        let frame = NSRect(x: 0, y: 0, width: 1200, height: 820)
        window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Serambi"
        window.minSize = NSSize(width: 760, height: 520)
        window.setFrameAutosaveName("SerambiMain")
        window.center()
        window.backgroundColor = NSColor(calibratedRed: 0.043, green: 0.055, blue: 0.075, alpha: 1)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        web = WKWebView(frame: frame, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.autoresizingMask = [.width, .height]
        web.setValue(false, forKey: "drawsBackground")
        window.contentView = web

        // Shown until the page paints, so a cold start never looks like a blank app.
        status = NSTextField(labelWithString: "Starting Serambi…")
        status.frame = NSRect(x: 0, y: frame.height / 2 - 14, width: frame.width, height: 28)
        status.alignment = .center
        status.textColor = NSColor(calibratedWhite: 0.6, alpha: 1)
        status.font = NSFont.systemFont(ofSize: 15, weight: .medium)
        status.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        web.addSubview(status)

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        bootstrap()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { window.makeKeyAndOrderFront(nil) }
        return true
    }

    // MARK: server + load
    private func bootstrap() {
        status.isHidden = false
        status.stringValue = "Connecting to \(base)…"
        DispatchQueue.global(qos: .userInitiated).async {
            var up = Self.probe(self.health)
            // Only ever start a server for a loopback address: a remote panel is
            // somebody else's process.
            if !up, self.isLoopback, let launcher = findLauncher() {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/bash")
                p.arguments = [launcher]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try? p.run()
                p.waitUntilExit()
                up = Self.waitUp(self.health, seconds: 40)
            } else if !up, !self.isLoopback {
                // Remote: give a slow network a moment before declaring failure.
                up = Self.waitUp(self.health, seconds: 10)
            }
            DispatchQueue.main.async {
                if up {
                    self.loadHome()
                } else {
                    self.status.isHidden = false
                    self.status.maximumNumberOfLines = 4
                    self.status.stringValue = "Could not reach \(self.base).\n"
                        + (self.isLoopback
                           ? "Is the panel installed? Run: serambi --doctor"
                           : "Check the address in Serambi ▸ Set Server Address…")
                }
            }
        }
    }

    private static func probe(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString) else { return false }
        var ok = false
        let sem = DispatchSemaphore(value: 0)
        var req = URLRequest(url: url)
        req.timeoutInterval = 2
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            if let h = resp as? HTTPURLResponse, h.statusCode == 200 { ok = true }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 5)
        return ok
    }

    private static func waitUp(_ urlString: String, seconds: Int) -> Bool {
        for _ in 0..<(seconds * 2) {
            if probe(urlString) { return true }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    @objc func loadHome() {
        guard let url = URL(string: home) else { return }
        web.load(URLRequest(url: url))
    }

    @objc func reloadPage() { web.reload() }

    @objc func openInBrowser() {
        if let u = URL(string: home) { NSWorkspace.shared.open(u) }
    }

    @objc func setServerAddress() {
        let alert = NSAlert()
        alert.messageText = "Server address"
        alert.informativeText = "The panel to open. Use a loopback address for a panel "
            + "on this Mac, or a tailnet name to reach one elsewhere.\n\n"
            + "Local:  http://127.0.0.1:8791\nTailnet:  http://your-machine.your-tailnet.ts.net"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 24))
        field.stringValue = configuredBase()
        field.placeholderString = kDefaultBase
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            let v = field.stringValue.trimmingCharacters(in: .whitespaces)
            if v.isEmpty {
                UserDefaults.standard.removeObject(forKey: "SerambiBaseURL")
            } else {
                UserDefaults.standard.set(v, forKey: "SerambiBaseURL")
            }
            bootstrap()
        }
    }

    // MARK: web view
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        status.isHidden = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        status.isHidden = false
        status.stringValue = "Load failed — " + error.localizedDescription
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Anything not pointing at our own panel belongs in the real browser.
        if action.navigationType == .linkActivated,
           let url = action.request.url,
           let host = url.host,
           let ourHost = URL(string: base)?.host,
           host != ourHost {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // target="_blank" links: hand them to the system browser rather than popping
    // a window inside the app.
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = navigationAction.request.url { NSWorkspace.shared.open(u) }
        return nil
    }

    // MARK: menu
    private func buildMenu() {
        let main = NSMenu()

        // App menu
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Serambi",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(withTitle: "Set Server Address…",
                        action: #selector(setServerAddress), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Serambi", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Serambi", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        // Edit menu — without it, ⌘C/⌘V/⌘A do nothing inside WKWebView.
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

        // View menu
        let viewItem = NSMenuItem()
        main.addItem(viewItem)
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(withTitle: "Reload", action: #selector(reloadPage), keyEquivalent: "r")
        viewMenu.addItem(withTitle: "Open in Browser", action: #selector(openInBrowser), keyEquivalent: "")
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Actual Size", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "0")
        viewItem.submenu = viewMenu

        // Window menu
        let winItem = NSMenuItem()
        main.addItem(winItem)
        let winMenu = NSMenu(title: "Window")
        winMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winItem.submenu = winMenu
        NSApp.windowsMenu = winMenu

        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
