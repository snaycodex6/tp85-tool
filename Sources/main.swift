import AppKit
import WebKit
import CoreLocation

if CommandLine.arguments.dropFirst().first == "--request" { commandMode() }

private final class PrinterHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var delegate: AppDelegate?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let delegate else { return replyHandler(nil, "Fenêtre fermée.") }
        delegate.userContentController(controller, didReceive: message, replyHandler: replyHandler)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate {
    private var window: NSWindow!
    private var view: WKWebView!
    private var page: URL!
    private let queue = DispatchQueue(label: "local.tp85tool.printer", qos: .userInitiated)
    #if TP85_WINDOW_CHECK
    private let service = CommandLine.arguments.contains("--offline") ? Service(devices: { [] }) : Service()
    #else
    private let service = Service()
    #endif
    private var writing = false
    private var updater: Task<Void, Never>?
    private var sharing = SharingHost()
    private let computerWiFi = ComputerWiFi()
    private var generation = 0
    private lazy var locationAccess = CLLocationManager()

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let handler = PrinterHandler()
        handler.delegate = self
        config.userContentController.addScriptMessageHandler(handler, contentWorld: .page, name: "printer")
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let size = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1280, height: 800)
        let rect = NSRect(x: 0, y: 0, width: min(990, size.width - 50), height: min(670, size.height - 70))
        window = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "TP85 Tool"
        window.contentMinSize = NSSize(width: 790, height: 555)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("TP85MainWindow")
        view = WKWebView(frame: rect, configuration: config)
        view.navigationDelegate = self
        view.allowsBackForwardNavigationGestures = false
        window.contentView = view
        guard let url = Bundle.main.url(forResource: "tp85ui", withExtension: "html") else {
            showFailure("Les ressources de l’application sont incomplètes.")
            return
        }
        page = url
        load()
        #if TP85_WINDOW_CHECK
        checkWindow(view)
        #else
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        updater = Task { @MainActor in
            var installed = false
            while !Task.isCancelled {
                do {
                    if !installed {
                        window.title = "TP85 Tool"
                        installed = try await Updates.install()
                    }
                    guard !Task.isCancelled, let view else { return }
                    if installed {
                        window.title = "TP85 Tool · Mise à jour installée, redémarrage en attente"
                        if !writing && !sharing.writing,
                           try await view.evaluateJavaScript("prepareUpdateRestart()") as? Bool == true,
                           !Task.isCancelled {
                            let config = NSWorkspace.OpenConfiguration()
                            config.createsNewApplicationInstance = true
                            do {
                                _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config)
                                NSApp.terminate(nil)
                                return
                            } catch {
                                _ = try? await view.evaluateJavaScript("document.body.inert=false;state.busy=false")
                            }
                        }
                    }
                } catch {
                    if !installed { window.title = "TP85 Tool · Mise à jour indisponible, nouvel essai dans une heure" }
                }
                try? await Task.sleep(for: installed ? .seconds(10) : .seconds(3600))
            }
        }
        #endif
    }

    private func load() {
        view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }

    private func menu() {
        let bar = NSMenu()
        func add(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let submenu = NSMenu(title: title)
            item.submenu = submenu
            bar.addItem(item)
            return submenu
        }
        let app = add("TP85 Tool")
        app.addItem(withTitle: "À propos de TP85 Tool", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Masquer TP85 Tool", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quitter TP85 Tool", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = add("Édition")
        for (title, action, key) in [("Annuler", "undo:", "z"), ("Rétablir", "redo:", "Z"), ("Couper", "cut:", "x"),
                                    ("Copier", "copy:", "c"), ("Coller", "paste:", "v"), ("Tout sélectionner", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        let windowMenu = add("Fenêtre")
        windowMenu.addItem(withTitle: "Fermer", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Réduire", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Agrandir", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windowMenu
        NSApp.mainMenu = bar
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        guard let view, message.frameInfo.isMainFrame, message.webView === view, view.url?.standardizedFileURL == page.standardizedFileURL,
              let body = message.body as? Object else {
            replyHandler(nil, "Requête non valide.")
            return
        }
        switch body.text("action") {
        case "computer_wifi_preview", "computer_wifi_apply", "computer_wifi_networks", "computer_wifi_signal":
            shareWiFi(body, reply: replyHandler)
        case "copy":
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            replyHandler(["ok": pasteboard.setString(body.text("text"), forType: .string)], nil)
        case "writing":
            writing = body["active"] as? Bool == true
            replyHandler(["ok": true], nil)
        default:
            queue.async { [service] in
                let result = service.run(body)
                DispatchQueue.main.async { replyHandler(result, nil) }
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String else { return }
        webView.callAsyncJavaScript("document.getElementById('app-version').textContent = 'v' + version",
                                    arguments: ["version": version], in: nil, in: .page, completionHandler: nil)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        generation += 1
    }

    private func shareWiFi(_ body: Object, reply: @escaping (Any?, String?) -> Void) {
        let start = ContinuousClock.now
        let isSignal = body.text("action") == "computer_wifi_signal"
        let listing = body.text("action") == "computer_wifi_networks" || isSignal
        let token = generation
        let deadline = SharingDeadline(elapsed: { start.duration(to: .now) })
        let pageValid = { [self] in
            generation == token && view != nil && view.url?.standardizedFileURL == page.standardizedFileURL &&
                window.isVisible && !window.isMiniaturized && !NSApp.isHidden && !writing
        }
        let active = { [self] in pageValid() && window.isKeyWindow && NSApp.isActive }
        guard active(), sharing.admit(otherWrite: writing) else {
            reply(["ok": false, "data": ["code": "cancelled", "error": "Fenêtre inactive ou opération en cours."]], nil)
            return
        }
        queue.async { [self] in
            // SecurityAgent and CoreLocation can briefly own the key window.
            let foreground = {
                deadline.foreground {
                    DispatchQueue.main.sync {
                        guard pageValid() else { return false }
                        return active() ? true : nil
                    }
                }
            }
            // A search must start in the foreground. An authorized result
            // remains valid if the user switches focus while the radio scans.
            let valid = {
                listing ? DispatchQueue.main.sync { pageValid() } : foreground()
            }
            let context = ComputerWiFi.Window(generation: token,
                elapsed: deadline.elapsed,
                valid: valid,
                requestAccess: {
                    self.requestNetworkAccess(deadline, active: active, pageValid: pageValid) && valid()
                },
                confirm: { network, device in
                    DispatchQueue.main.sync {
                        guard active() else { return false }
                        return deadline.confirm(pageValid: pageValid) { valid in
                            self.confirmSharing(network, device: device, valid: valid)
                        }
                    }
                },
                writing: { value in
                    if value && !foreground() { return false }
                    return DispatchQueue.main.sync {
                        if !value {
                            self.sharing.endWrite()
                            return true
                        }
                        guard active(), deadline.elapsed() < .seconds(60) else { return false }
                        return self.sharing.beginWrite(otherWrite: self.writing)
                    }
                })
            let result = isSignal
                ? computerWiFi.measureSignal(body, window: context)
                : computerWiFi.run(body, service: service, window: context)
            DispatchQueue.main.async {
                self.sharing.finish()
                reply(result, nil)
            }
        }
    }

    // Only for a user-initiated preview or network search. Never start location updates.
    private func requestNetworkAccess(_ deadline: SharingDeadline, active: () -> Bool, pageValid: () -> Bool) -> Bool {
        let requested = DispatchQueue.main.sync {
            guard pageValid() else { return false }
            if locationAccess.authorizationStatus == .authorizedAlways { return true }
            guard active(), locationAccess.authorizationStatus == .notDetermined else { return false }
            return deadline.startPermission { locationAccess.requestWhenInUseAuthorization() }
        }
        guard requested else { return false }
        return deadline.permission {
            DispatchQueue.main.sync {
                guard pageValid() else { return false }
                let status = locationAccess.authorizationStatus
                return status == .notDetermined ? nil : status == .authorizedAlways
            }
        }
    }

    private func confirmSharing(_ network: ActiveWiFi, device: USBDevice, valid: @escaping () -> Bool) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Remplacer les réglages Wi-Fi de l’imprimante ?"
        let detail = network.auth == "OPEN"
            ? "Ce réseau ouvert ne chiffre pas les échanges."
            : "Le Mac demandera la clé de ce réseau au trousseau de l’utilisateur, puis au trousseau système si elle est absente. La clé sera transmise à cette imprimante par USB."
        let compatibility = network.confirmWPA2
            ? "Le Mac indique un réseau personnel sans préciser la version. Confirmez uniquement si ce réseau accepte WPA2 en 2,4 GHz."
            : "Le réseau doit être disponible en 2,4 GHz."
        let security = ["OPEN": "ouvert", "WPAPSK": "WPA personnel", "WPA2PSK": "WPA2 personnel"][network.auth] ?? network.auth
        alert.informativeText = """
        Réseau « \(network.ssid) » (\(security))
        Imprimante USB \(device.model) · \(device.id)

        \(compatibility)

        \(detail) L’adresse IP sera attribuée automatiquement (DHCP).
        """
        alert.addButton(withTitle: "Annuler")
        alert.addButton(withTitle: network.confirmWPA2 ? "Transmettre en WPA2" : "Transmettre")
        let timeout = Timer(timeInterval: 0.1, repeats: true) { _ in
            if NSApp.modalWindow === alert.window && !valid() {
                NSApp.abortModal()
            }
        }
        RunLoop.main.add(timeout, forMode: .modalPanel)
        defer { timeout.invalidate() }
        return valid() && alert.runModal() == .alertSecondButtonReturn
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let local = navigationAction.targetFrame?.isMainFrame == true &&
            navigationAction.request.url?.standardizedFileURL == page.standardizedFileURL
        decisionHandler(local ? .allow : .cancel)
    }

    private func showFailure(_ text: String) {
        let alert = NSAlert()
        alert.messageText = "TP85 Tool"
        alert.informativeText = text
        alert.runModal()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        generation += 1
        if writing || sharing.writing { showFailure("L’interface a été interrompue. Relisez les réglages de l’imprimante avant tout nouvel envoi.") }
        writing = false
        load()
    }

    private func mayClose() -> Bool {
        guard writing || sharing.writing else { return true }
        let alert = NSAlert()
        alert.messageText = "Enregistrement en cours"
        alert.informativeText = "En quittant maintenant, les réglages risquent de ne pas être vérifiés."
        alert.addButton(withTitle: "Attendre")
        alert.addButton(withTitle: "Quitter quand même")
        guard alert.runModal() == .alertSecondButtonReturn else { return false }
        // Closing the last window also triggers applicationShouldTerminate.
        writing = false
        sharing.endWrite()
        return true
    }

    private func detachView() {
        updater?.cancel()
        guard let view else { return }
        generation += 1
        view.configuration.userContentController.removeScriptMessageHandler(forName: "printer", contentWorld: .page)
        view.navigationDelegate = nil
        window.contentView = nil
        self.view = nil
    }

    func windowWillClose(_ notification: Notification) { detachView() }
    func applicationWillTerminate(_ notification: Notification) { detachView() }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        mayClose() ? .terminateNow : .terminateCancel
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        mayClose()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard view != nil else { return false }
        window?.makeKeyAndOrderFront(nil)
        return true
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
