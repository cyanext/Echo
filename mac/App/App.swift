// 回响极薄 macOS 外壳：常驻菜单栏 + 开窗显 Dock + 拉起内置 Go 服务（Contents/Helpers/echo serve）
import AppKit
import Foundation

@main
@MainActor
final class EchoThinApp: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var mainWindow: MainWindow?
    private var serverProc: Process?
    private var serverStdin: Pipe?
    private var serverURL: URL?
    private var serverToken: String = ""
    private var quietLaunch = false

    static func main() {
        // 老用户 ~/.local/bin/ech 软链指向 Contents/MacOS/Echo，或直接传 CLI 子命令时，立即 execv 转发到内置 Go CLI
        let args = CommandLine.arguments
        let invoked = URL(fileURLWithPath: args.first ?? "").lastPathComponent.lowercased()
        let cliCmds: Set<String> = ["search", "list", "segments", "read", "context", "backup", "index", "mv", "move", "resume", "install-skill", "schema", "serve", "version", "help", "-h", "--help", "-v", "--version"]
        let isCLI = invoked == "ech" || (args.count > 1 && cliCmds.contains(args[1]))
        if isCLI {
            let bin: String
            if let envBin = ProcessInfo.processInfo.environment["ECHO_BIN"], !envBin.isEmpty {
                bin = envBin
            } else {
                // 通过 realpath 解析真实二进制位置，兼容 ~/.local/bin/ech 等软链调用（Bundle.main.bundleURL 会指向软链目录）
                var realExe = Bundle.main.executablePath ?? (args.first ?? "")
                if let resolved = realpath(realExe, nil) {
                    realExe = String(cString: resolved)
                    free(resolved)
                }
                let helpersBin = URL(fileURLWithPath: realExe)
                    .deletingLastPathComponent() // MacOS
                    .deletingLastPathComponent() // Contents
                    .appendingPathComponent("Helpers/echo").path
                bin = FileManager.default.isExecutableFile(atPath: helpersBin)
                    ? helpersBin
                    : Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/echo").path
            }
            var cArgs: [UnsafeMutablePointer<CChar>?] = [strdup(bin)]
            for a in args.dropFirst() { cArgs.append(strdup(a)) }
            cArgs.append(nil)
            execv(bin, cArgs)
            fputs("回响：无法执行命令行程序 \(bin)\n", stderr)
            exit(127)
        }
        let app = NSApplication.shared
        let delegate = EchoThinApp()
        app.delegate = delegate
        app.run()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        let e = NSAppleEventManager.shared().currentAppleEvent
        quietLaunch = e?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        if quietLaunch { NSApp.setActivationPolicy(.accessory) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MigrateDefaults.runIfNeeded()
        ensureCLISymlink()
        NSApp.mainMenu = buildMainMenu()
        installStatusBar()
        startServerAndOpen(showWindow: !quietLaunch)
    }

    private func ensureCLISymlink() {
        let fm = FileManager.default
        let target = helperPath()
        guard fm.isExecutableFile(atPath: target) else { return }
        let binDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/bin")
        let link = binDir.appendingPathComponent("ech")
        try? fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        if let cur = try? fm.destinationOfSymbolicLink(atPath: link.path), cur == target { return }
        if fm.fileExists(atPath: link.path) || (try? fm.attributesOfItem(atPath: link.path)) != nil {
            try? fm.removeItem(at: link)
        }
        try? fm.createSymbolicLink(atPath: link.path, withDestinationPath: target)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        try? serverStdin?.fileHandleForWriting.close()
        serverStdin = nil
        if let p = serverProc, p.isRunning {
            p.terminate()
            let deadline = Date().addingTimeInterval(2.5)
            while p.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
    }

    private func installStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "EchoStatus"
        if let btn = item.button {
            btn.image = Self.statusBarIcon()
            btn.toolTip = "回响"
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "打开回响", action: #selector(openMainWindow), keyEquivalent: "o")
        menu.addItem(withTitle: "立即备份", action: #selector(triggerBackup), keyEquivalent: "b")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出回响", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
    }

    /// 还原回响三根竖条单色模板图标（18×18，随系统菜单栏深浅色自动适配）
    private static func statusBarIcon() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let k: CGFloat = 14 / 440
            let w = 100 * k
            let bars: [(x: CGFloat, h: CGFloat)] = [(326, 440), (472, 300), (618, 170)]
            let alphas: [CGFloat] = [1, 0.75, 0.5]
            for (i, b) in bars.enumerated() {
                let r = NSRect(x: 2.8 + (b.x - 326) * k, y: 9 - b.h * k / 2, width: w, height: b.h * k)
                NSColor.black.withAlphaComponent(alphas[i]).setFill()
                NSBezierPath(roundedRect: r, xRadius: w / 2, yRadius: w / 2).fill()
            }
            return true
        }
        img.isTemplate = true
        return img
    }

    private func helperPath() -> String {
        if let env = ProcessInfo.processInfo.environment["ECHO_BIN"], !env.isEmpty { return env }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/echo").path
    }

    private func startServerAndOpen(showWindow: Bool) {
        let bin = helperPath()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        var args = ["serve", "--addr", "127.0.0.1:0", "--watch-stdin"]
        if let web = ProcessInfo.processInfo.environment["ECHO_WEB"], !web.isEmpty {
            args += ["--web", web]
        }
        proc.arguments = args
        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.standardError
        do {
            try proc.run()
        } catch {
            showError("无法启动回响后台服务", error.localizedDescription)
            return
        }
        serverStdin = inPipe
        serverProc = proc

        // 在后台带超时逐行扫描握手 JSON {"addr":"127.0.0.1:<port>","token":"<hex>"}
        DispatchQueue.global(qos: .userInitiated).async {
            let fh = outPipe.fileHandleForReading
            var buf = Data()
            var foundAddr: String?
            var foundToken = ""
            let deadline = Date().addingTimeInterval(10.0)
            var linesRead = 0
            while Date() < deadline && linesRead < 32 {
                let chunk = fh.availableData
                if chunk.isEmpty { break }
                buf.append(chunk)
                while let nl = buf.firstIndex(of: 0x0A) {
                    let line = buf.prefix(upTo: nl)
                    buf.removeSubrange(...nl)
                    linesRead += 1
                    if let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                       let a = obj["addr"] as? String, !a.isEmpty {
                        foundAddr = a
                        foundToken = obj["token"] as? String ?? ""
                        break
                    }
                }
                if foundAddr != nil || buf.count > 65536 { break }
            }
            DispatchQueue.main.async {
                guard let addr = foundAddr, let url = URL(string: "http://\(addr)/") else {
                    self.showError("后台服务握手失败", "请重新打开回响。")
                    return
                }
                self.serverURL = url
                self.serverToken = foundToken
                if showWindow { self.openMainWindow() }
            }
            // 持续排空子进程 stdout，防止 64KB 管道缓冲写满阻塞 Go 服务
            while true {
                let rest = fh.availableData
                if rest.isEmpty { break }
            }
        }
    }

    @objc func openMainWindow() {
        guard let url = serverURL else { return }
        if mainWindow == nil {
            let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.22.0"
            mainWindow = MainWindow(url: url, token: serverToken, version: ver) { [weak self] in
                self?.updateDockPolicy()
            }
        }
        mainWindow?.show()
    }

    @objc func triggerBackup() {
        guard let base = serverURL, let host = base.host, let port = base.port,
              let url = URL(string: "http://\(host):\(port)/api/backup") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(serverToken, forHTTPHeaderField: "X-Echo-Token")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{}".utf8)
        URLSession.shared.dataTask(with: req).resume()
    }

    private func updateDockPolicy() {
        let hasOpenWindow = NSApp.windows.contains { w in
            !(w is NSPanel) && w.styleMask.contains(.titled) && w.level == .normal && (w.isVisible || w.isMiniaturized)
        }
        let want: NSApplication.ActivationPolicy = hasOpenWindow ? .regular : .accessory
        if NSApp.activationPolicy() != want { NSApp.setActivationPolicy(want) }
    }

    private func showError(_ title: String, _ detail: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        a.runModal()
    }

    private func buildMainMenu() -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            top.submenu = m
            bar.addItem(top)
        }
        add("回响", [
            NSMenuItem(title: "关于回响", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""),
            .separator(),
            NSMenuItem(title: "隐藏回响", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"),
            .separator(),
            NSMenuItem(title: "退出回响", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ])
        add("编辑", [
            NSMenuItem(title: "撤销", action: Selector(("undo:")), keyEquivalent: "z"),
            NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "Z"),
            .separator(),
            NSMenuItem(title: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"),
        ])
        add("窗口", [
            NSMenuItem(title: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"),
            NSMenuItem(title: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
        ])
        return bar
    }
}
