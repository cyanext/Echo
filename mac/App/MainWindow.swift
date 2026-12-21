// 极薄主窗口：WKWebView 加载本地 Go 服务 http://127.0.0.1:<port>/，仅通过 window.echoShell 提供原生能力桥接
import AppKit
import ServiceManagement
import WebKit

@MainActor
final class MainWindow: NSObject, NSWindowDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    let window: NSWindow
    let webView: WKWebView
    private let originHost: String
    private let originPort: Int
    private let onWindowChanged: () -> Void

    init(url: URL, token: String, version: String, onWindowChanged: @escaping () -> Void) {
        self.originHost = url.host ?? "127.0.0.1"
        self.originPort = url.port ?? 80
        self.onWindowChanged = onWindowChanged

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "回响"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 480, height: 540)
        window.backgroundColor = NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: 0.094, green: 0.098, blue: 0.114, alpha: 1)
                : NSColor(srgbRed: 0.988, green: 0.988, blue: 0.988, alpha: 1)
        }
        if !window.setFrameUsingName("EchoMainWindow") { window.center() }
        window.setFrameAutosaveName("EchoMainWindow")

        let cfg = WKWebViewConfiguration()
        let bridgeJS = """
        (function() {
          const pending = new Map();
          let seq = 0;
          window.__echoShellResolve = function(id, val, err) {
            const p = pending.get(id);
            if (!p) return;
            pending.delete(id);
            if (err) p.reject(new Error(err)); else p.resolve(val);
          };
          function invoke(action, payload) {
            return new Promise((resolve, reject) => {
              const id = ++seq;
              pending.set(id, { resolve, reject });
              window.webkit.messageHandlers.echoShell.postMessage({ id, action, payload: payload || {} });
            });
          }
          const shellApi = {
            kind: "mac",
            version: \(Self.jsString(version)),
            token: \(Self.jsString(token)),
            pickFolder: (dir) => invoke("pickFolder", { dir: dir || "" }),
            revealInFinder: (path) => invoke("revealInFinder", { path }),
            openExternal: (url) => invoke("openExternal", { url }),
            copy: (text) => invoke("copyText", { text }),
            setTheme: (theme) => invoke("setTheme", { theme }),
            setLaunchAtLogin: (enabled) => invoke("setLaunchAtLogin", { enabled: !!enabled }),
            windowDrag: () => invoke("windowDrag", {})
          };
          document.addEventListener("mousedown", function(e) {
            if (e.button !== 0) return;
            if (e.target && e.target.closest && e.target.closest("button,a,input,select,textarea,[role='button'],[data-no-drag]")) return;
            if (e.target && e.target.closest && e.target.closest("[data-app-drag]")) {
              invoke("windowDrag", {});
            }
          }, true);
          window.__echoKind = "mac";
          window.__echoToken = \(Self.jsString(token));
          window.__echoShell = shellApi;
        })();
        """
        cfg.userContentController.addUserScript(WKUserScript(source: bridgeJS, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: cfg)
        webView.setValue(false, forKey: "drawsBackground")

        super.init()
        cfg.userContentController.add(self, name: "echoShell")
        webView.navigationDelegate = self
        window.delegate = self
        window.contentView = webView
        webView.load(URLRequest(url: url))
    }

    func show() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        onWindowChanged()
    }

    func windowDidBecomeKey(_ notification: Notification) { onWindowChanged() }
    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { self.onWindowChanged() }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else {
            decisionHandler(.cancel); return
        }
        if scheme == "about" { decisionHandler(.allow); return }
        if scheme == "http" && url.host == originHost && (url.port ?? 80) == originPort {
            decisionHandler(.allow); return
        }
        if navigationAction.targetFrame?.isMainFrame != false, ["http", "https", "mailto"].contains(scheme) {
            NSWorkspace.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame,
              let reqURL = message.frameInfo.request.url,
              reqURL.host == originHost, (reqURL.port ?? 80) == originPort,
              let body = message.body as? [String: Any],
              let id = body["id"] as? Int,
              let action = body["action"] as? String else { return }
        let payload = body["payload"] as? [String: Any] ?? [:]

        switch action {
        case "pickFolder":
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            if let dir = payload["dir"] as? String, !dir.isEmpty {
                panel.directoryURL = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath)
            }
            let picked = panel.runModal() == .OK ? panel.url?.path : nil
            resolve(id, value: picked)
        case "revealInFinder":
            if let p = payload["path"] as? String, !p.isEmpty {
                let u = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
                NSWorkspace.shared.activateFileViewerSelecting([u])
            }
            resolve(id, value: true)
        case "openExternal":
            if let s = payload["url"] as? String, let u = URL(string: s),
               let sch = u.scheme?.lowercased(), ["http", "https", "mailto"].contains(sch) {
                NSWorkspace.shared.open(u)
            }
            resolve(id, value: true)
        case "copyText":
            if let text = payload["text"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            resolve(id, value: true)
        case "setTheme":
            let theme = payload["theme"] as? String ?? "system"
            NSApp.appearance = theme == "light" ? NSAppearance(named: .aqua) : theme == "dark" ? NSAppearance(named: .darkAqua) : nil
            resolve(id, value: true)
        case "setLaunchAtLogin":
            let enabled = payload["enabled"] as? Bool ?? false
            do {
                if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                resolve(id, value: SMAppService.mainApp.status == .enabled)
            } catch {
                resolve(id, value: nil, error: error.localizedDescription)
            }
        case "windowDrag":
            if let ev = NSApp.currentEvent {
                window.performDrag(with: ev)
            }
            resolve(id, value: true)
        default:
            resolve(id, value: nil, error: "不支持的操作：\(action)")
        }
    }

    private func resolve(_ id: Int, value: Any?, error: String? = nil) {
        let valJSON: String
        if let v = value, let data = try? JSONSerialization.data(withJSONObject: [v]), let s = String(data: data, encoding: .utf8) {
            valJSON = String(s.dropFirst().dropLast())
        } else {
            valJSON = "null"
        }
        let errJSON = error.map(Self.jsString) ?? "null"
        webView.evaluateJavaScript("window.__echoShellResolve && window.__echoShellResolve(\(id), \(valJSON), \(errJSON))")
    }

    private static func jsString(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [s]), let str = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(str.dropFirst().dropLast())
    }
}
