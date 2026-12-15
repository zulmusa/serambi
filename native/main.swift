// Serambi — a standalone macOS wrapper around the local panel.
//
// A real .app: own Dock icon, own window, own menu bar. No Chrome, no tabs, no
// address bar. If the panel is not running it starts it, so double-clicking the
// icon is always enough.
//
// Nothing about the machine is compiled in: the panel address and whether to
// start a local panel live in preferences, reached from Settings (⌘,). About
// carries the licence and the attribution required by the MIT terms this is
// built on.
import Cocoa
import WebKit
import UserNotifications

private let kDefaultBase = "http://127.0.0.1:8791"
private let kRepoURL = "https://github.com/zulmusa/serambi"
private let kCopyright = "Copyright © 2026 zul.musa"

private enum Pref {
    static let baseURL = "SerambiBaseURL"
    static let autoStart = "SerambiAutoStart"
    static let launcher = "SerambiLauncher"
}

private func configuredBase() -> String {
    if let s = UserDefaults.standard.string(forKey: Pref.baseURL),
       !s.trimmingCharacters(in: .whitespaces).isEmpty {
        return s.hasSuffix("/") ? String(s.dropLast()) : s
    }
    if let e = ProcessInfo.processInfo.environment["SERAMBI_URL"], !e.isEmpty {
        return e.hasSuffix("/") ? String(e.dropLast()) : e
    }
    return kDefaultBase
}

private func autoStartEnabled() -> Bool {
    let d = UserDefaults.standard
    if d.object(forKey: Pref.autoStart) == nil { return true }
    return d.bool(forKey: Pref.autoStart)
}

/// Where the panel's launcher lives, if this is a local install. Remote setups
/// have no launcher here and do not need one.
private func findLauncher() -> String? {
    let fm = FileManager.default
    var candidates: [String] = []
    if let s = UserDefaults.standard.string(forKey: Pref.launcher) { candidates.append(s) }
    if let e = ProcessInfo.processInfo.environment["SERAMBI_LAUNCHER"] { candidates.append(e) }
    if let h = ProcessInfo.processInfo.environment["SERAMBI_HOME"] {
        candidates.append(h + "/bin/serambi")
    }
    candidates.append(NSHomeDirectory() + "/serambi/bin/serambi")
    candidates.append(NSHomeDirectory() + "/.local/bin/serambi")
    return candidates.first { fm.isExecutableFile(atPath: $0) }
}

private var appVersion: String {
    let d = Bundle.main.infoDictionary
    let v = d?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    let b = d?["CFBundleVersion"] as? String ?? "1"
    return "\(v) (\(b))"
}

// MARK: - Settings window

final class SettingsController: NSObject {
    var window: NSWindow!
    var onSave: (() -> Void)?
    private var urlField: NSTextField!
    private var autoStartBox: NSButton!
    private var statusLabel: NSTextField!

    override init() {
        super.init()
        build()
    }

    private func build() {
        let w: CGFloat = 470, h: CGFloat = 300
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: w, height: h),
            styleMask: [.titled, .closable],
            backing: .buffered, defer: false)
        window.title = "Serambi Settings"
        window.isReleasedWhenClosed = false
        guard let content = window.contentView else { return }

        func caption(_ text: String, _ y: CGFloat) {
            let t = NSTextField(labelWithString: text)
            t.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            t.textColor = NSColor.secondaryLabelColor
            t.frame = NSRect(x: 24, y: y, width: w - 48, height: 18)
            content.addSubview(t)
        }

        caption("SERVER ADDRESS", h - 46)

        urlField = NSTextField(frame: NSRect(x: 24, y: h - 80, width: w - 48, height: 26))
        urlField.placeholderString = kDefaultBase
        urlField.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        urlField.autoresizingMask = [.width]
        content.addSubview(urlField)

        let hint = NSTextField(labelWithString:
            "A loopback address for a panel on this Mac, or a tailnet name for one\n"
            + "elsewhere — for example http://your-machine.your-tailnet.ts.net")
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = NSColor.tertiaryLabelColor
        hint.frame = NSRect(x: 24, y: h - 126, width: w - 48, height: 32)
        content.addSubview(hint)

        autoStartBox = NSButton(checkboxWithTitle:
            "Start the panel automatically when it is not running",
            target: nil, action: nil)
        autoStartBox.frame = NSRect(x: 24, y: h - 162, width: w - 48, height: 20)
        content.addSubview(autoStartBox)

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.textColor = NSColor.secondaryLabelColor
        statusLabel.frame = NSRect(x: 24, y: h - 196, width: w - 48, height: 18)
        content.addSubview(statusLabel)

        func button(_ title: String, _ x: CGFloat, _ width: CGFloat,
                    _ action: Selector) -> NSButton {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded
            b.frame = NSRect(x: x, y: 18, width: width, height: 30)
            return b
        }
        content.addSubview(button("Reset", 24, 84, #selector(resetToDefault)))
        content.addSubview(button("Test", 116, 74, #selector(testConnection)))

        let save = button("Save", w - 24 - 96, 96, #selector(save))
        save.keyEquivalent = "\r"
        content.addSubview(save)

        let cancel = button("Cancel", w - 24 - 96 - 8 - 96, 96, #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        content.addSubview(cancel)
    }

    func show() {
        urlField.stringValue = configuredBase()
        autoStartBox.state = autoStartEnabled() ? .on : .off
        statusLabel.stringValue = "Changes take effect after Save."
        statusLabel.textColor = NSColor.secondaryLabelColor
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func normalised() -> String {
        var v = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { return "" }
        let low = v.lowercased()
        if !low.hasPrefix("http://") && !low.hasPrefix("https://") { v = "http://" + v }
        while v.hasSuffix("/") { v.removeLast() }
        return v
    }

    @objc private func resetToDefault() {
        urlField.stringValue = kDefaultBase
        statusLabel.stringValue = "Default restored — Save to apply."
        statusLabel.textColor = NSColor.secondaryLabelColor
    }

    @objc private func testConnection() {
        let v = normalised()
        guard let url = URL(string: v), url.host != nil else {
            statusLabel.stringValue = "That is not a valid address."
            statusLabel.textColor = .systemRed
            return
        }
        statusLabel.stringValue = "Checking \(v)…"
        statusLabel.textColor = NSColor.secondaryLabelColor
        var req = URLRequest(url: url.appendingPathComponent("api/health"))
        req.timeoutInterval = 4
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { [weak self] _, resp, err in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                    self.statusLabel.stringValue = "Panel reached — that address works."
                    self.statusLabel.textColor = .systemGreen
                } else {
                    let why = err?.localizedDescription ?? "no answer"
                    self.statusLabel.stringValue = "No panel there (\(why))."
                    self.statusLabel.textColor = .systemRed
                }
            }
        }.resume()
    }

    @objc private func save() {
        let v = normalised()
        if !v.isEmpty, URL(string: v)?.host == nil {
            statusLabel.stringValue = "That is not a valid address."
            statusLabel.textColor = .systemRed
            return
        }
        let d = UserDefaults.standard
        if v.isEmpty || v == kDefaultBase {
            d.removeObject(forKey: Pref.baseURL)   // the default is the default
        } else {
            d.set(v, forKey: Pref.baseURL)
        }
        d.set(autoStartBox.state == .on, forKey: Pref.autoStart)
        window.close()
        onSave?()
    }

    @objc private func cancel() {
        window.close()
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    var window: NSWindow!
    var web: WKWebView!
    var status: NSTextField!
    private var settings: SettingsController?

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

        // WKWebView has no Notification API. The page's window.SerambiNotify
        // becomes this message handler, and the handler posts a real macOS
        // notification — so "reply ready" works with the window in the
        // background, which is the whole point of it.
        let ucc = WKUserContentController()
        ucc.add(self, name: "serambiNotify")
        let bridge = """
        window.SerambiNotify = { post: function (s) {
            window.webkit.messageHandlers.serambiNotify.postMessage(String(s));
        } };
        """
        ucc.addUserScript(WKUserScript(source: bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController = ucc

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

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

        // Debug hooks: useful for screenshots and for checking these panels on a
        // new macOS without clicking through the menu.
        let env = ProcessInfo.processInfo.environment
        if env["SERAMBI_OPEN_SETTINGS"] == "1" { openSettings() }
        if env["SERAMBI_OPEN_ABOUT"] == "1" { showAbout() }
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
        let loopback = isLoopback
        let mayStart = autoStartEnabled() && loopback
        DispatchQueue.global(qos: .userInitiated).async {
            var up = Self.probe(self.health)
            // Only ever start a server for a loopback address: a remote panel is
            // somebody else's process.
            if !up, mayStart, let launcher = findLauncher() {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/bash")
                p.arguments = [launcher]
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                try? p.run()
                p.waitUntilExit()
                up = Self.waitUp(self.health, seconds: 40)
            } else if !up, !loopback {
                // Remote: give a slow network a moment before declaring failure.
                up = Self.waitUp(self.health, seconds: 10)
            }
            DispatchQueue.main.async {
                if up {
                    self.loadHome()
                } else {
                    self.status.isHidden = false
                    self.status.maximumNumberOfLines = 4
                    self.status.stringValue = "Could not reach \(self.base)\n"
                        + (loopback
                           ? "Is the panel installed? Run: serambi --doctor"
                           : "Check the address in Serambi ▸ Settings… (⌘,)")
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

    @objc func openSettings() {
        if settings == nil {
            let s = SettingsController()
            s.onSave = { [weak self] in self?.bootstrap() }
            settings = s
        }
        settings?.show()
    }

    @objc func openRepo() {
        if let u = URL(string: kRepoURL) { NSWorkspace.shared.open(u) }
    }

    // MARK: about
    @objc func showAbout() {
        let body: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let credits = NSMutableAttributedString(
            string: "A sidecar web panel for Hermes Agent.\n"
                  + "Use your agent from a tablet or any browser, on your own network.\n\n",
            attributes: body)

        func line(_ text: String, link: String? = nil) {
            var attrs = body
            if let link = link, let url = URL(string: link) {
                attrs[.link] = url
                attrs[.foregroundColor] = NSColor.linkColor
            }
            credits.append(NSAttributedString(string: text + "\n", attributes: attrs))
        }

        credits.append(NSAttributedString(
            string: kCopyright + "\n",
            attributes: [.font: NSFont.systemFont(ofSize: 11),
                         .foregroundColor: NSColor.labelColor]))
        line("github.com/zulmusa/serambi", link: kRepoURL)
        line("Not affiliated with Nous Research.")
        line("Hermes Agent is MIT © 2025 Nous Research.")

        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Serambi",
            .applicationVersion: appVersion,
            .version: "",
            .credits: credits,
        ])
    }

    // MARK: notifications from the page
    func userContentController(_ controller: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        guard message.name == "serambiNotify",
              let body = message.body as? String,
              let data = body.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let content = UNMutableNotificationContent()
        content.title = (obj["title"] as? String) ?? "Serambi"
        content.body = (obj["body"] as? String) ?? ""
        content.sound = .default
        let tag = (obj["tag"] as? String) ?? "serambi"
        let req = UNNotificationRequest(identifier: tag, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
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
                        action: #selector(showAbout), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…",
                        action: #selector(openSettings), keyEquivalent: ",")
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

        // Help menu
        let helpItem = NSMenuItem()
        main.addItem(helpItem)
        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(withTitle: "Serambi on GitHub", action: #selector(openRepo), keyEquivalent: "")
        helpItem.submenu = helpMenu
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
