import AppKit
import WebKit

if CommandLine.arguments.dropFirst().first == "--request" { commandMode() }

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "printer")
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
        guard message.frameInfo.isMainFrame, message.webView === view, view.url?.standardizedFileURL == page.standardizedFileURL,
              let body = message.body as? Object else {
            replyHandler(nil, "Requête non valide.")
            return
        }
        switch body.text("action") {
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
        if writing { showFailure("L’interface a été interrompue. Relisez les réglages de l’imprimante avant tout nouvel envoi.") }
        writing = false
        load()
    }

    private func mayClose() -> Bool {
        guard writing else { return true }
        let alert = NSAlert()
        alert.messageText = "Enregistrement en cours"
        alert.informativeText = "En quittant maintenant, les réglages risquent de ne pas être vérifiés."
        alert.addButton(withTitle: "Attendre")
        alert.addButton(withTitle: "Quitter quand même")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        mayClose() ? .terminateNow : .terminateCancel
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard mayClose() else { return false }
        writing = false
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window?.makeKeyAndOrderFront(nil)
        return true
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
