// 右栏的网页：对话（Web/index.html）和总览（Web/overview.html），都走 echo://app/ 取文件和数据。
import AppKit
import SwiftUI
import WebKit

extension WKWebView {
    /// 对话和总览共用：echo://app/ 取文件，网页发 window.webkit.messageHandlers.echo 给 Swift，加载前不闪白
    @MainActor static func echo(scheme: EchoScheme, handler: WKScriptMessageHandler) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(scheme, forURLScheme: "echo")
        cfg.userContentController.add(handler, name: "echo")
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.setValue(false, forKey: "drawsBackground")
        w.navigationDelegate = EchoWebGuard.shared
        return w
    }
}

/// 这两个网页只加载 echo://app/ 的页面。点了回复里的链接（http、https、mailto）交给系统打开，不在这里开：
/// 外部网页要是开在这个视图里，就拿得到给回响发消息的通道（写剪贴板、打开会话），原来的页面也回不来
@MainActor final class EchoWebGuard: NSObject, WKNavigationDelegate {
    static let shared = EchoWebGuard()

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else { decisionHandler(.cancel); return }
        if scheme == "echo" || scheme == "about" { decisionHandler(.allow); return }
        if navigationAction.targetFrame?.isMainFrame != false, ["http", "https", "mailto"].contains(scheme) { NSWorkspace.shared.open(url) }
        decisionHandler(.cancel)
    }

    /// 消息是不是回响自己的页面（主框架、echo://）发来的
    static func trusted(_ message: WKScriptMessage) -> Bool {
        message.frameInfo.isMainFrame && message.frameInfo.request.url?.scheme?.lowercased() == "echo"
    }
}

// MARK: - 右栏：对话

/// 整理好的一份对话页数据：JSON 字节、内嵌图片表、会话目录与是否本机
struct EchoSessionPayload: @unchecked Sendable {
    var json: Data
    var media: [String: EchoMedia]
    var cwd: String
    var local: Bool
}

/// 右栏显示的东西：一个会话，或一个合集（几个会话连起来）
enum EchoTarget: Hashable {
    case session(EchoSession)
    case collection(EchoCollection, [EchoSession])

    var title: String {
        switch self {
        case .session(let s): return s.meta.title
        case .collection(let c, _): return c.title
        }
    }

    /// 哪个会话（合集）：内容变了 key 跟着变，id 不变
    var id: String {
        switch self {
        case .session(let s): return s.id
        case .collection(let c, _): return c.id
        }
    }

    /// 内容变了（会话又写了、合集成员变了、改了名）才重新整理
    var key: String {
        switch self {
        case .session(let s):
            // 读原会话时，原会话又写了也要重新整理
            let o = EchoRename.originalURL(for: s).flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? -1
            return "\(s.id)|\(s.size)|\(o)"
        case .collection(let c, let m): return "\(c.id)|\(c.title)|" + m.map { "\($0.id):\($0.size)" }.joined(separator: ",")
        }
    }

    func loadPayload() throws -> EchoSessionPayload {
        switch self {
        case .session(let s):
            // 本机会话、原文件还在：从原会话整理，备份里不存的思考过程和图片也看得到；原会话删了才读备份
            let res = try EchoExport.exportWeb(EchoRename.originalURL(for: s) ?? s.url, computer: s.computer)
            var d = res.json
            var meta = d["meta"] as! [String: Any]
            let isLocal = s.computer == EchoPrefs.computerName
            meta["local"] = isLocal
            meta["size"] = ByteCountFormatter.string(fromByteCount: s.size, countStyle: .file)   // 标题栏写电脑和大小（左栏会话行不写）
            if s.url.path.contains("/.Trash/") { meta["trash"] = s.url.path }
            // 从这里分支：这个会话从哪一轮分出来的、从它分出去了哪些（对话页标题下面、每一轮的分支按钮旁边写）
            let first = (d["turns"] as? [[String: Any]])?.first { $0["role"] as? String == "user" }?["text"] as? String
            let rel = EchoBranch.relations(sid: s.sessionId, firstUser: first)
            if let of = rel.of { meta["branchOf"] = of }
            if !rel.branches.isEmpty { meta["branches"] = rel.branches }   // 最近删除里打开的：标题下面写「在废纸篓里，只能查看」加「恢复」
            if !s.meta.cwd.isEmpty { meta["cwd"] = s.meta.cwd }   // 挪过文件夹的，恢复命令用新文件夹
            let cwd = meta["cwd"] as? String ?? ""
            meta["resume"] = EchoResume.command(s.app, cwd: cwd, id: meta["id"] as? String ?? s.sessionId)
            d["meta"] = meta
            let data = try JSONSerialization.data(withJSONObject: d)
            return EchoSessionPayload(json: data, media: res.media, cwd: cwd, local: isLocal)
        case .collection(let c, let m):
            let d = try EchoExport.exportCollection(m.map { ($0.url, $0.computer) }, id: c.id, title: c.title)
            let data = try JSONSerialization.data(withJSONObject: d)
            return EchoSessionPayload(json: data, media: [:], cwd: "", local: false)
        }
    }
}

struct EchoConversation: View {
    let target: EchoTarget
    var at: Double?
    var q: String? = nil          // 从搜索结果进来：在 at 那一处查找这个词
    var ver: String? = nil        // 从总览点版本号进来：先按版本号找要点
    var seq = 0                   // 同一处再点一次也跳
    @State private var loading = false
    @State private var failed: String?

    var body: some View {
        ZStack {
            EchoWebView(target: target, at: at, q: q, ver: ver, seq: seq, loading: $loading, failed: $failed)
            if let f = failed {
                VStack(spacing: 6) {
                    Text("会话打不开").font(.headline)
                    Text(f).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct EchoWebView: NSViewRepresentable {
    let target: EchoTarget
    var at: Double?
    var q: String?
    var ver: String?
    var seq: Int
    @Binding var loading: Bool
    @Binding var failed: String?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let w = WKWebView.echo(scheme: context.coordinator.scheme, handler: context.coordinator)
        context.coordinator.web = w
        return w
    }

    func updateNSView(_ w: WKWebView, context: Context) {
        context.coordinator.show(target, at: at, q: q, ver: ver, seq: seq, loading: $loading, failed: $failed)
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        let scheme = EchoScheme()
        weak var web: WKWebView?
        private var current: String?
        private var currentID: String?
        private var currentAt: Double?
        private var currentSeq = 0
        private var waiting: String?   // 正在整理、还没打开的会话（key）
        private var currentCwd = ""
        private var currentLocal = false

        func show(_ t: EchoTarget, at: Double?, q: String?, ver: String?, seq: Int, loading: Binding<Bool>, failed: Binding<String?>) {
            let key = t.key
            if key == current {
                // 同一个会话已经开着：只换跳转位置；搜索结果进来的在那一处查找关键词
                if let q, seq != currentSeq {
                    currentSeq = seq; currentAt = at
                    let arg = (try? JSONSerialization.data(withJSONObject: [q], options: .fragmentsAllowed)).flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
                    web?.evaluateJavaScript("window.echoFind && window.echoFind(\(arg)[0], \(at.map { String(Int($0)) } ?? "0"))")
                } else if q == nil, let at, at != currentAt {
                    currentAt = at
                    web?.evaluateJavaScript("window.echoJump && window.echoJump(\(Int(at)), \(Self.js(ver ?? "")))")
                } else if q == nil, at == nil, seq != currentSeq {
                    currentSeq = seq; currentAt = nil
                    web?.evaluateJavaScript("window.echoEnd && window.echoEnd()")
                }
                return
            }
            // 同一个会话又写了（正在进行的会话）：重新整理后停在原来读到的地方、留着页面里的查找词，不再跳回搜索命中或总览点进来的那一处
            let same = t.id == currentID && seq == currentSeq && at == currentAt && web != nil
            currentAt = at
            currentSeq = seq
            current = key
            currentID = t.id
            failed.wrappedValue = nil
            if !same {
                loading.wrappedValue = true
                // 整理超过 0.15 秒（长会话）才先打开灰块占位，短的直接换，不闪一下
                waiting = key
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self, self.waiting == key else { return }
                    self.web?.load(URLRequest(url: URL(string: "echo://app/index.html?skel=1")!))
                }
            }
            load(t, key: key, keep: same, jump: Self.jump(at, q, ver), loading: loading, failed: failed)
        }

        static func jump(_ at: Double?, _ q: String?, _ ver: String?) -> String {
            var jump = at.map { "&at=\(Int($0))" } ?? ""
            if let q, let e = q.addingPercentEncoding(withAllowedCharacters: .alphanumerics) { jump += "&q=" + e }
            if let ver, let e = ver.addingPercentEncoding(withAllowedCharacters: .alphanumerics) { jump += "&v=" + e }
            return jump
        }

        private func load(_ t: EchoTarget, key: String, keep: Bool, jump: String, loading: Binding<Bool>, failed: Binding<String?>) {
            Task.detached(priority: .userInitiated) {
                let r = Result { () -> EchoSessionPayload in
                    if let p = Self.cached(key) { return p }
                    let p = try t.loadPayload()
                    Self.remember(key, p)
                    return p
                }
                await MainActor.run {
                    guard self.current == key else { return }   // 整理期间又点了别的会话
                    loading.wrappedValue = false
                    self.waiting = nil
                    switch r {
                    case .success(let payload):
                        self.currentCwd = payload.cwd
                        self.currentLocal = payload.local
                        if keep { self.swapKeeping(payload, key: key, fallback: jump) } else { self.open(payload, jump) }
                    case .failure(let e):
                        failed.wrappedValue = e.localizedDescription
                        self.web?.loadHTMLString("", baseURL: nil)   // 换掉占位，只留出错说明
                    }
                }
            }
        }

        // 最近打开过的几个会话整理好的数据留在内存里，来回切换时不用再读一遍（key 带着文件状态，会话又写了就换新的）
        nonisolated(unsafe) private static var recent: [(String, EchoSessionPayload)] = []
        nonisolated private static let lock = NSLock()
        nonisolated static func cached(_ key: String) -> EchoSessionPayload? {
            lock.lock(); defer { lock.unlock() }
            return recent.first { $0.0 == key }?.1
        }
        nonisolated static func remember(_ key: String, _ p: EchoSessionPayload) {
            lock.lock(); defer { lock.unlock() }
            recent.removeAll { $0.0 == key }
            recent.insert((key, p), at: 0)
            if recent.count > 6 { recent.removeLast() }
        }

        private func open(_ payload: EchoSessionPayload, _ jump: String) {
            let token = UUID().uuidString
            scheme.sessions = [token: payload]
            web?.load(URLRequest(url: URL(string: "echo://app/index.html?s=\(token)\(jump)")!))
        }

        /// 同一个会话又写了：新内容整理好以后，在换页前一刻问网页读到哪（echoKeep），新页面停回原处。
        /// 用户正在滚动时网页回答 busy，半秒后再问，免得换页时丢掉这期间滚过的距离；网页还没加载好时用原来的跳转
        private func swapKeeping(_ payload: EchoSessionPayload, key: String, fallback: String) {
            web?.evaluateJavaScript("window.echoKeep ? window.echoKeep() : ''") { r, _ in
                guard self.current == key else { return }
                let keep = r as? String ?? ""
                if keep == "busy" {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.swapKeeping(payload, key: key, fallback: fallback) }
                    return
                }
                self.open(payload, keep.isEmpty ? fallback : keep)
            }
        }

        /// 字符串写成 JS 字面量
        static func js(_ s: String) -> String {
            (try? JSONSerialization.data(withJSONObject: [s])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        }

        /// 网页里点「复制恢复命令」：{copy: 命令}；废纸篓里那份点「恢复」：{restore: 路径}，点「彻底删除」：{purge: 路径}
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard EchoWebGuard.trusted(message), let body = message.body as? [String: Any] else { return }
            if let p = body["restore"] as? String { EchoState.shared.restoreViewed(p); return }
            if let p = body["purge"] as? String { EchoState.shared.purgeViewed(p); return }
            if let n = (body["branch"] as? NSNumber)?.intValue, let sid = body["sid"] as? String {   // 每一轮下面的分支按钮
                let p = EchoBranch.prompt(sid: sid, turn: n)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(p + " ", forType: .string)   // 末尾留空格，粘贴后接着打字不会粘到轮次上
                if !EchoState.shared.running { EchoState.shared.backupNow() }   // 刚聊完的这一轮也进备份，新会话的 ech 读得到
                web?.evaluateJavaScript("window.echoBranched && window.echoBranched(\(n), \(Self.js(p)))")
                return
            }
            if let path = body["open"] as? String {   // 「接自…」、新对话列表：打开那个会话，跳到那一轮
                EchoState.shared.openAt = (body["at"] as? NSNumber)?.doubleValue
                EchoState.shared.openSessionID = path
                return
            }
            if let raw = body["openFile"] as? String {   // 点击文件/文件夹药丸：本机存在时打开或访达定位
                guard currentLocal else {
                    web?.evaluateJavaScript("window.echoToast && window.echoToast(\"非本机会话的文件无法直接打开\")")
                    return
                }
                guard let url = EchoScheme.resolveLocalPath(raw, cwd: currentCwd),
                      FileManager.default.fileExists(atPath: url.path) else {
                    web?.evaluateJavaScript("window.echoToast && window.echoToast(\"文件已移动或不存在\")")
                    return
                }
                if (body["reveal"] as? Bool) == true {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } else {
                    NSWorkspace.shared.open(url)
                }
                return
            }
            guard let cmd = body["copy"] as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(cmd, forType: .string)
        }
    }
}

// MARK: - 总览

/// 总览：网页 Web/overview.html，数据是 EchoState.overview（echo://app/overview.json）；还没整理好时网页自己画灰块占位
struct EchoOverview: View {
    @EnvironmentObject var state: EchoState
    var body: some View {
        EchoOverviewWeb(data: state.overview)
    }
}

struct EchoOverviewWeb: NSViewRepresentable {
    let data: Data?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let w = WKWebView.echo(scheme: context.coordinator.scheme, handler: context.coordinator)
        context.coordinator.web = w
        context.coordinator.scheme.overview = data
        w.load(URLRequest(url: URL(string: "echo://app/overview.html")!))   // 先打开：没数据时网页画占位
        return w
    }

    func updateNSView(_ w: WKWebView, context: Context) {
        guard let data, data != context.coordinator.scheme.overview else { return }
        context.coordinator.scheme.overview = data
        w.evaluateJavaScript("window.echoReload && window.echoReload()")   // 数据到了或更新了：保留当前选的周，重新取数
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        let scheme = EchoScheme()
        weak var web: WKWebView?

        /// 网页里点了会话：{open: 会话 id}；点了已删除会话的「删统计」：{forget: 电脑/会话 ID}
        func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
            guard EchoWebGuard.trusted(message), let body = message.body as? [String: Any] else { return }
            if let f = body["forget"] as? String { EchoState.shared.forgetStats(f); return }
            guard let id = body["open"] as? String else { return }
            EchoState.shared.openAt = (body["at"] as? NSNumber)?.doubleValue
            EchoState.shared.openVer = (body["ver"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            EchoState.shared.openSessionID = id
        }
    }
}

/// echo://app/<文件>：页面文件取自 .app 的 Resources/Web，session.json 是当前会话整理好的数据，pic 是会话内嵌图片，file-img 是本机图片文件只读代理，overview.json 是总览的数据
final class EchoScheme: NSObject, WKURLSchemeHandler {
    var sessions: [String: EchoSessionPayload] = [:]
    var overview: Data?

    /// 解析路径：展开 ~，相对路径基于会话文件夹 cwd；返回标准化本地 URL
    static func resolveLocalPath(_ raw: String, cwd: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: (expanded as NSString).standardizingPath)
        }
        guard !cwd.isEmpty else { return nil }
        let joined = (cwd as NSString).appendingPathComponent(expanded)
        return URL(fileURLWithPath: (joined as NSString).standardizingPath)
    }

    private static let imageMimes: [String: String] = [
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
        "webp": "image/webp", "svg": "image/svg+xml", "bmp": "image/bmp",
        "tif": "image/tiff", "tiff": "image/tiff", "heic": "image/heic",
    ]

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let name = url.lastPathComponent
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func q(_ k: String) -> String { query.first { $0.name == k }?.value ?? "" }

        var body: Data?
        var mime: String?
        if name == "session.json" {
            body = sessions[q("s")]?.json
            mime = "application/json; charset=utf-8"
        } else if name == "pic" {
            if let m = sessions[q("s")]?.media[q("id")] {
                body = m.data
                mime = m.mime
            }
        } else if name == "file-img" {
            if let sess = sessions[q("s")], sess.local,
               let fileURL = Self.resolveLocalPath(q("path"), cwd: sess.cwd),
               let imgMime = Self.imageMimes[fileURL.pathExtension.lowercased()],
               let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               vals.isRegularFile == true, (vals.fileSize ?? 0) <= 30 * 1024 * 1024 {
                body = try? Data(contentsOf: fileURL)
                mime = imgMime
            }
        } else if name == "overview.json" {
            body = overview ?? Data("{}".utf8)   // 还没整理好：空对象，网页画占位
            mime = "application/json; charset=utf-8"
        } else if name == "prices.json" {
            body = EchoPrices.merged()          // 内置的加上每周拉到的
            mime = "application/json; charset=utf-8"
        } else if let res = Bundle.main.resourceURL {
            body = try? Data(contentsOf: res.appendingPathComponent("Web").appendingPathComponent(name))
        }
        guard let body else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let types = ["html": "text/html", "css": "text/css", "js": "text/javascript", "json": "application/json", "svg": "image/svg+xml"]
        let contentType = mime ?? ((types[url.pathExtension] ?? "application/octet-stream") + "; charset=utf-8")
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                        headerFields: ["Content-Type": contentType, "Cache-Control": "no-store"])!)
        task.didReceive(body)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}
