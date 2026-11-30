// 检查更新（照 PicBox 的 Updater）：启动 5 秒后查一次，之后每 24 小时一次，读 GitHub 上回响的发版列表，只发一个 GET，不带本机信息。
// 有新版弹提示：更新、稍后、跳过这个版本。点更新：下载安装包、解压，核对包标识、签名和版本号，等正在跑的备份（连同更新索引）跑完，退出后用脚本换掉程序包再打开。
// 不能跳过的版本：发版说明里写着这一版已经删掉了第几步以前的升级转换（<!-- echo-migrate-floor: N -->，build.sh release 按 EchoMigrate.removedUpTo 生成）。
// 本机转换做到第 m 步：比本机新的发版里，挑删到的不超过 m 的最新那一版（它还带着本机要做的转换），打开时做完转换、等启动时的那次备份跑完，再自动接着升到最新。
// 不能跳过的只有「删掉转换之前的最后一版」：没删过转换时直接升到最新，删一批就多一个中间版。这样新版本可以放心删掉旧的转换（EchoMigrate）。
// 设置里关掉「自动检查更新」后只在手动点「检查更新」时查（经过中间版后接着升照样自动）。测试时 ECHO_UPDATE_URL 指向本地的发版列表（file://）。
import AppKit
import Security

@MainActor
final class EchoUpdate: NSObject {
    static let shared = EchoUpdate()
    static let repo = "cyanext/Echo"
    static var releasesPage: URL { URL(string: "https://github.com/\(repo)/releases")! }
    private static let skipKey = "updateSkipVersion"   // 用户点了「跳过这个版本」的版本号
    private static let targetKey = "updateTarget"      // 先经过中间版时用户要升到的最新版：还没到就在下次打开时自动接着升

    private var busy = false          // 正在检查、下载或提示框开着，不重复开始
    private var open: [NSAlert] = []  // 正在显示的提示框，显示期间要留着
    private var handlers: [ObjectIdentifier: (Int) -> Void] = [:]
    private var timer: Timer?

    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// 发版标签 app-v0.13.0 → 0.13.0
    nonisolated static func version(fromTag tag: String) -> String {
        var t = Substring(tag)
        if t.hasPrefix("app-") { t = t.dropFirst(4) }
        if t.hasPrefix("v") || t.hasPrefix("V") { t = t.dropFirst() }
        return String(t)
    }

    /// 按点分的数字逐段比，0.13.0 比 0.9.1 新
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// 一个发版：版本号、删掉了第几步以前的转换、安装包、说明
    struct Release: Equatable { let ver: String; let floor: Int; let zip: URL; let notes: String }

    /// 发版说明里的 <!-- echo-migrate-floor: N -->：这一版删掉了第 N 步以前的转换。没有写的（加这个之前的发版）当 0
    nonisolated static func migrateFloor(_ body: String) -> Int {
        guard let r = body.range(of: #"<!--\s*echo-migrate-floor:\s*(\d+)\s*-->"#, options: .regularExpression) else { return 0 }
        return Int(body[r].filter(\.isNumber)) ?? 0
    }

    /// GitHub 发版列表 → 正式的、有安装包的发版
    nonisolated static func releases(_ json: Any?) -> [Release]? {
        guard let list = json as? [[String: Any]] else { return nil }
        return list.compactMap { r in
            guard r["draft"] as? Bool != true, r["prerelease"] as? Bool != true, let tag = r["tag_name"] as? String,
                  let zip = (r["assets"] as? [[String: Any]] ?? []).first(where: { ($0["name"] as? String)?.hasSuffix(".zip") == true })?["browser_download_url"] as? String,
                  let url = URL(string: zip) else { return nil }
            let body = r["body"] as? String ?? ""
            let notes = body.replacingOccurrences(of: #"<!--[\s\S]*?-->"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            return Release(ver: version(fromTag: tag), floor: migrateFloor(body), zip: url, notes: notes)
        }
    }

    /// 这次升到哪：本机转换做到第 done 步，比本机新的发版里挑删到的不超过 done 的最新那一版（还带着本机要做的转换）。
    /// 都删过头了（本机的转换没做完，新版又都删掉了它要的那几步）时 next 是 nil，先不升。没有新版时整个是 nil
    nonisolated static func pick(_ list: [Release], current: String, done: Int) -> (next: Release?, latest: Release)? {
        let newer = list.filter { isNewer($0.ver, than: current) }.sorted { isNewer($1.ver, than: $0.ver) }
        guard let latest = newer.last else { return nil }
        return (newer.last { $0.floor <= done }, latest)
    }

    func start() {
        guard Bundle.main.bundlePath.hasSuffix(".app"), timer == nil else { return }
        // 经过中间版、还没升到最新：打开后（转换在启动时已经做完）自动接着升，不管设置里开没开自动检查
        let d = UserDefaults.standard
        if let t = d.string(forKey: Self.targetKey), !Self.isNewer(t, than: Self.current) { d.removeObject(forKey: Self.targetKey) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            if d.string(forKey: Self.targetKey) != nil { self.check(manual: false, continuing: true) }
            else if EchoPrefs.autoUpdate { self.check(manual: false) }
        }
        let t = Timer(timeInterval: 24 * 3600, repeats: true) { _ in
            MainActor.assumeIsolated { if EchoPrefs.autoUpdate { self.check(manual: false) } }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// manual：用户手动点的，没新版、出错都要告诉他，也不管「跳过这个版本」。continuing：经过中间版后接着升的那一步，不再问
    func check(manual: Bool, continuing: Bool = false) {
        guard !busy else { return }
        busy = true
        let env = ProcessInfo.processInfo.environment["ECHO_UPDATE_URL"]
        var req = URLRequest(url: env.flatMap(URL.init(string:)) ?? URL(string: "https://api.github.com/repos/\(Self.repo)/releases?per_page=50")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Echo", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let list = Self.releases(data.flatMap { try? JSONSerialization.jsonObject(with: $0) })
            DispatchQueue.main.async {
                self.busy = false
                self.handle(list, manual: manual, continuing: continuing)
            }
        }.resume()
    }

    private func handle(_ list: [Release]?, manual: Bool, continuing: Bool) {
        guard let list else {
            if manual { alert("检查更新失败", "无法连接 GitHub，请稍后再试。") }
            return
        }
        let d = UserDefaults.standard
        guard let (found, latest) = Self.pick(list, current: Self.current, done: EchoPrefs.migrated) else {
            d.removeObject(forKey: Self.targetKey)
            if manual { alert("已是最新版本", "回响 v\(Self.current)") }
            return
        }
        guard let next = found else {
            if manual { alert("先不能升级", "这台电脑上旧版本留下的数据还没转换完，新版本已经不带这一步了。重新打开回响，转换做完后再检查更新。") }
            return
        }
        if continuing { download(next); return }
        if !manual && d.string(forKey: Self.skipKey) == latest.ver { return }
        var notes = next.notes
        if notes.count > 600 { notes = String(notes.prefix(600)) + "…" }
        let hop = next.ver == latest.ver ? ""
            : "最新是 v\(latest.ver)。这次先升到 v\(next.ver)：它会把旧版本留下的数据转换一遍，打开后自动接着升到最新。\n\n"
        busy = true
        show("回响有新版本 v\(latest.ver)", "当前版本 v\(Self.current)。\n\n" + hop + notes, ["更新", "稍后", "跳过这个版本"]) { i in
            self.busy = false
            if i == 2 { d.set(latest.ver, forKey: Self.skipKey) }
            else if i == 0 {
                if next.ver != latest.ver { d.set(latest.ver, forKey: Self.targetKey) }
                self.download(next)
            }
        }
    }

    /// 下载、解压，核对解出来的程序和本程序是同一个（包标识、签名），再装
    private func download(_ rel: Release) {
        busy = true
        URLSession.shared.downloadTask(with: rel.zip) { file, _, err in
            var app: URL?
            var reason = "安装包下载或解压失败，请稍后再试。"
            if let file, err == nil {
                let fm = FileManager.default
                let dir = fm.temporaryDirectory.appendingPathComponent("回响更新-" + UUID().uuidString)
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let zip = dir.appendingPathComponent("update.zip")
                try? fm.moveItem(at: file, to: zip)
                let t = Process()
                t.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                t.arguments = ["-x", "-k", zip.path, dir.path]
                try? t.run(); t.waitUntilExit()
                let found = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
                    .first { $0.pathExtension == "app" && Bundle(url: $0)?.bundleIdentifier == Bundle.main.bundleIdentifier }
                if let found {
                    let ver = Bundle(url: found)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                    if !Self.sameSigner(found) { reason = "安装包的签名与当前版本不一致，未安装。请到 GitHub 下载新版本。" }
                    else if ver != rel.ver { reason = "安装包的版本（\(ver ?? "未知")）和发版（\(rel.ver)）对不上，未安装。" }
                    else { app = found }
                }
            }
            DispatchQueue.main.async {
                self.busy = false
                guard let app else { self.alert("更新失败", reason); return }
                self.install(app)
            }
        }.resume()
    }

    /// 新包要满足当前程序的签名要求（同一个包标识、同一张证书）。自己编译的临时签名没有证书可比，只核对包标识
    nonisolated static func sameSigner(_ new: URL) -> Bool {
        var me: SecCode?, mine: SecStaticCode?, req: SecRequirement?, other: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine else { return false }
        SecCodeCopySigningInformation(mine, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        let flags = (info as? [String: Any])?[kSecCodeInfoFlags as String] as? UInt32 ?? 0
        if flags & SecCodeSignatureFlags.adhoc.rawValue != 0 { return true }
        guard SecCodeCopyDesignatedRequirement(mine, [], &req) == errSecSuccess, let req,
              SecStaticCodeCreateWithPath(new as CFURL, [], &other) == errSecSuccess, let other else { return false }
        return SecStaticCodeCheckValidity(other, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), req) == errSecSuccess
    }

    /// 备份跑到一半不退出（清理、自动清理是先挪走旧的再放新的，中途退出会少一份）：等这次备份和之后的更新索引跑完，等的时候不开始新的。
    /// 经过中间版接着升时，也就等到了它打开后的转换（启动时同步做完）和启动时的那次备份
    private func whenIdle(_ then: @escaping () -> Void) {
        guard EchoState.shared.running else { then(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.whenIdle(then) }
    }

    /// 等备份跑完、退出回响，退干净后用一段脚本换程序包：旧的先挪开，新的拷进去，失败就换回旧的；最后重新打开
    private func install(_ app: URL) {
        let dest = Bundle.main.bundlePath
        guard FileManager.default.isWritableFile(atPath: (dest as NSString).deletingLastPathComponent) else {
            show("无法自动更新", "没有权限替换 \(dest)，请到 GitHub 下载新版本。", ["打开下载页", "取消"]) { i in
                if i == 0 { NSWorkspace.shared.open(Self.releasesPage) }
            }
            return
        }
        EchoState.shared.updating = true
        if EchoState.shared.running { NSLog("回响更新：等这次备份跑完再安装") }
        whenIdle { self.replace(app, dest) }
    }

    private func replace(_ app: URL, _ dest: String) {
        let script = """
        while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done
        rm -rf "$DEST.old"
        if mv "$DEST" "$DEST.old" && /usr/bin/ditto "$NEW" "$DEST"; then rm -rf "$DEST.old"; else rm -rf "$DEST"; mv "$DEST.old" "$DEST"; fi
        /usr/bin/xattr -cr "$DEST"
        /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST"
        open "$DEST"
        """
        let t = Process()
        t.executableURL = URL(fileURLWithPath: "/bin/sh")
        t.arguments = ["-c", "nohup /bin/sh -c '\(script.replacingOccurrences(of: "'", with: "'\\''"))' >/dev/null 2>&1 &"]
        t.environment = ["DEST": dest, "NEW": app.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        do { try t.run(); t.waitUntilExit() } catch { EchoState.shared.updating = false; alert("更新失败", error.localizedDescription); return }
        NSApp.terminate(nil)
    }

    private func alert(_ title: String, _ text: String) { show(title, text, []) { _ in } }

    /// 提示框不用 runModal：模态时定时备份停下；改成浮在最上层、不卡程序的窗口，点按钮后回调第几个按钮（从 0 开始）
    private func show(_ title: String, _ text: String, _ buttons: [String], done: @escaping (Int) -> Void) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        for b in buttons.isEmpty ? ["好"] : buttons { a.addButton(withTitle: b) }
        for (i, b) in a.buttons.enumerated() { b.tag = i; b.target = self; b.action = #selector(pressed(_:)) }
        a.layout()
        let w = a.window
        w.level = .floating
        w.center()
        open.append(a)
        handlers[ObjectIdentifier(w)] = done
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    @objc private func pressed(_ b: NSButton) {
        guard let w = b.window else { return }
        let done = handlers.removeValue(forKey: ObjectIdentifier(w))
        w.orderOut(nil)
        open.removeAll { $0.window == w }
        done?(b.tag)
    }
}
