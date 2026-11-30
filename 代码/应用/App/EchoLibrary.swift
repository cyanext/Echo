// 会话列表：读备份目录下所有电脑的会话，按会话目录（cwd）排成多级目录树。
// 每个会话的标题、时间、项目路径要扫一遍文件才知道，按「路径 + 大小 + 修改时间」缓存在本机索引库里（EchoCache）。
import Foundation

struct EchoSessionMeta: Codable, Hashable {
    var title = "", cwd = "", start = "", end = ""
    var sid: String?       // Codex：session_meta 里的会话 ID（Claude 的会话 ID 就是文件名）
    var sub: Bool?         // Codex：子代理的会话（自动审批 guardian、分派的子任务），照样备份，列表里不显示
    var empty: Bool?       // 空会话：没有你发的消息，也没有 AI 的回复（比如只敲了一条 /resume），照样备份，列表里不显示
}

struct EchoSession: Identifiable, Hashable {
    var id: String { url.path }
    let url: URL
    let sessionId: String
    let computer: String
    let size: Int64
    let meta: EchoSessionMeta
    var app: EchoSource = .claude
    var merged: String? = nil   // 几台电脑上都有这个会话时的说明（EchoMerge）：「在 <电脑> 上接着聊过」「分叉」
    var endDate: Date? { EchoTime.parse(meta.end) }
    var projectPath: String { meta.cwd.isEmpty ? url.deletingLastPathComponent().lastPathComponent : meta.cwd }
    /// 显示用的标题：没有标题时（标题就是会话 ID、或空着）写「未命名会话」
    var displayTitle: String { EchoSession.displayTitle(meta.title, id: sessionId) }
    static func displayTitle(_ title: String, id: String) -> String { title.isEmpty || title == id ? "未命名会话" : title }
}

/// 目录树的一级：名字、子目录、直接在这一级开的会话
struct EchoDir: Identifiable, Hashable {
    var id: String { path }
    let path: String
    let name: String
    let children: [EchoDir]
    let sessions: [EchoSession]
    var count: Int { sessions.count + children.reduce(0) { $0 + $1.count } }
    var last: Date? { ([sessions.first?.endDate] + children.map(\.last)).compactMap { $0 }.max() }
    var all: [EchoSession] { sessions + children.flatMap(\.all) }
    func contains(_ id: String?) -> Bool { id != nil && (sessions.contains { $0.id == id } || children.contains { $0.contains(id) }) }
}

/// 会话目录拆成各级名字：家目录下的去掉家目录；以「.」开头的目录（.worktrees、.claude）和它下面的算进上一级。
/// 先把路径里的替身（符号链接）换成真实路径：~/Desktop/客户文档 是 ~/伙伴云NAS/客户文档 的替身，从两边打开的会话归到同一个目录。
/// 左栏目录树、总览的项目归类共用这一套
enum EchoPath {
    static func parts(_ path: String) -> (home: Bool, comps: [String]) {
        let path = real(path)
        if let g = group(path) { return (false, [g]) }
        let home = NSHomeDirectory()
        let under = path == home || path.hasPrefix(home + "/")
        var comps = (under ? String(path.dropFirst(home.count)) : path).split(separator: "/").map(String.init)
        if let dot = comps.firstIndex(where: { $0.hasPrefix(".") }), dot >= 2 { comps = Array(comps[..<dot]) }
        return (under, comps)
    }

    /// 看着抽象的文件夹归成一个好懂的目录，下面不再分级（「codex 的路径都有点抽象」）：
    /// Claude 的后台任务调 Codex（codex exec）时在 ~/.claude/jobs/<编号>/tmp 下；Codex 桌面版不选项目时在 ~/Documents/Codex/<日期>/<名字>；
    /// 各种临时目录（/tmp、/var/folders、Claude 的 scratchpad）
    static func group(_ path: String) -> String? {
        let home = NSHomeDirectory()
        if path.hasPrefix(home + "/.claude/jobs/") { return "Codex 后台任务" }
        if path.hasPrefix(home + "/Documents/Codex/") { return "Codex 临时对话" }
        if ["/private/tmp/", "/tmp/", "/private/var/folders/", "/var/folders/"].contains(where: { path.hasPrefix($0) }) || path == "/private/tmp" { return "临时文件夹" }
        return nil
    }

    /// 左栏里归出来的目录（不是真的文件夹）：路径是「/」加名字
    static func isGroup(_ path: String) -> Bool { ["/Codex 后台任务", "/Codex 临时对话", "/临时文件夹"].contains(path) }

    /// 真实存在、但名字看不出是什么的文件夹，左栏和总览换个名字显示，路径不变：Codex 默认建的「New project」
    static let alias = [NSHomeDirectory() + "/Documents/New project": "Codex 默认项目"]

    private static var cache: [String: String] = [:]
    private static let lock = NSLock()

    /// 一级一级往下查，遇到替身换成它指向的位置；查到不存在的那一级为止，后面原样接上（会话的文件夹可能已经删了、改名了）。
    /// 同一个路径只查一次（左栏每行都要用）。要改名、移动文件夹时用 resolve，现查不用缓存：回响常驻，文件夹后来换成了软链时缓存里还是旧的
    static func real(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        lock.lock(); let hit = cache[path]; lock.unlock()
        if let hit { return hit }
        let out = resolve(path)
        lock.lock(); cache[path] = out; lock.unlock()
        return out
    }

    /// 同 real，每次现查
    static func resolve(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        let fm = FileManager.default
        var done: [String] = [], hops = 0                      // 已经查过、确实存在的各级
        var rest = path.split(separator: "/").map(String.init)
        var exists = true
        while !rest.isEmpty {
            let c = rest.removeFirst()
            if c == "." || c.isEmpty { continue }
            if c == ".." { if !done.isEmpty { done.removeLast() }; continue }
            let next = "/" + (done + [c]).joined(separator: "/")
            if exists, let dest = try? fm.destinationOfSymbolicLink(atPath: next), hops < 16 {
                hops += 1
                if dest.hasPrefix("/") { done = [] }
                rest = dest.split(separator: "/").map(String.init) + rest   // 相对的从当前这一级往下接，「..」在上面处理
                continue
            }
            if exists, !fm.fileExists(atPath: next) { exists = false }   // 查不到的那一级起原样接上，不再查替身
            done.append(c)
        }
        return "/" + done.joined(separator: "/")
    }

}

/// 多个文件同时处理：并发算每一项，结果按原顺序。f 要线程安全
/// 64 位 FNV-1a：判断一段内容变没变（缓存的键、文件开头的校验），不防有意的碰撞
enum EchoHash {
    static func fnv<S: Sequence>(_ bytes: S, _ seed: UInt64 = 0xcbf29ce484222325) -> UInt64 where S.Element == UInt8 {
        var h = seed
        for b in bytes { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }
}

enum EchoParallel {
    static func map<T, R>(_ items: [T], _ f: (T) -> R) -> [R] {
        var out = [R?](repeating: nil, count: items.count)
        out.withUnsafeMutableBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: items.count) { buf[$0] = f(items[$0]) }
        }
        return out.map { $0! }
    }
}

enum EchoTime {
    nonisolated(unsafe) private static let frac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) private static let plain = ISO8601DateFormatter()
    /// Claude Code 的时间「2026-11-04T11:41:10.072Z」按位置取数字直接算（fastEpoch），别的格式才用格式器：
    /// 格式器要拿 ICU 的全局锁，几十万行并发处理时线程全卡在锁上（11-22 实测总览冷启动 15 秒，换掉后 1 秒）
    static func parse(_ s: String) -> Date? {
        if s.isEmpty { return nil }
        if let t = fastEpoch(s) { return Date(timeIntervalSince1970: t) }
        return frac.date(from: s) ?? plain.date(from: s)
    }

    /// 只认「YYYY-MM-DDTHH:MM:SS[.小数]」后面跟 Z 或「+08:00」这样的时区（git 的提交时间），认不出返回 nil
    static func fastEpoch(_ s: String) -> Double? {
        let u = Array(s.utf8)
        func num(_ i: Int, _ n: Int) -> Int? {
            var v = 0
            for k in i..<i + n { let c = u[k]; guard c >= 48, c <= 57 else { return nil }; v = v * 10 + Int(c - 48) }
            return v
        }
        guard u.count >= 20, u[4] == 45, u[7] == 45, u[10] == 84, u[13] == 58, u[16] == 58,
              let y = num(0, 4), let m = num(5, 2), let d = num(8, 2), let H = num(11, 2), let M = num(14, 2), let S = num(17, 2),
              (1...12).contains(m), (1...31).contains(d), H < 24, M < 60, S < 61 else { return nil }
        var i = 19, frac = 0.0
        if u[i] == 46 {
            var scale = 0.1
            i += 1
            while i < u.count, u[i] >= 48, u[i] <= 57 { frac += Double(u[i] - 48) * scale; scale /= 10; i += 1 }
        }
        var off = 0
        if i == u.count - 6, u[i] == 43 || u[i] == 45, u[i + 3] == 58, let oh = num(i + 1, 2), let om = num(i + 4, 2), oh < 24, om < 60 {
            off = (u[i] == 43 ? 1 : -1) * (oh * 3600 + om * 60)
        } else {
            guard i == u.count - 1, u[i] == 90 else { return nil }
        }
        return Double(daysFromCivil(y, m, d) * 86400 + H * 3600 + M * 60 + S - off) + frac
    }

    /// 公历日期到 1970-01-01 的天数（Howard Hinnant 的算法）
    static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    static func formatted(_ d: Date, _ fmt: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = fmt
        return f.string(from: d)
    }

    /// 今天 14:05；11月18日 14:05；2025年3月2日
    /// 左栏每行都调，格式器建一次反复用（每次新建很慢，拖动排序后重画会卡）
    nonisolated(unsafe) private static let shortFormats: [DateFormatter] = ["今天 HH:mm", "昨天 HH:mm", "M月d日 HH:mm", "yyyy年M月d日"].map {
        let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateFormat = $0; return f
    }

    static func short(_ d: Date?) -> String {
        guard let d else { return "" }
        let cal = Calendar.current
        let i = cal.isDateInToday(d) ? 0 : cal.isDateInYesterday(d) ? 1 : cal.isDate(d, equalTo: Date(), toGranularity: .year) ? 2 : 3
        return shortFormats[i].string(from: d)
    }
}

enum EchoSessionScan {
    private static let needleTs = Array("\"timestamp\":\"".utf8)
    private static let needleCwd = Array("\"cwd\":\"".utf8)
    private static let needleUser = Array("\"type\":\"user\"".utf8)
    private static let needleTitles = ["\"type\":\"custom-title\"", "\"type\":\"ai-title\""].map { Array($0.utf8) }

    private static let needleCodexUser = Array("\"role\":\"user\"".utf8), needleCodexAsst = Array("\"role\":\"assistant\"".utf8)
    private static let needleMeta = Array("\"type\":\"session_meta\"".utf8)

    /// Codex 的会话：项目路径、会话 ID 取 session_meta；起止时间、第一句话和 EchoExport.codexConversation 一致。标题在扫列表时另按 session_index.jsonl 换
    static func readCodex(_ url: URL) throws -> EchoSessionMeta {
        var m = EchoSessionMeta(), firstUser = "", hasAI = false
        try EchoLines.each(url) { line in
            let b = EchoLines.trim(line)
            if m.sid == nil, EchoLines.has(b, needleMeta), let d = json(b), let p = d["payload"] as? [String: Any] {
                m.sid = p["id"] as? String ?? ""
                m.cwd = p["cwd"] as? String ?? ""
                m.sub = !(p["source"] is String)   // 子代理的 source 是 {"subagent": …}
                return
            }
            let isUser = EchoLines.has(b, needleCodexUser)
            guard isUser || EchoLines.has(b, needleCodexAsst), EchoLines.has(b, needleTs) else { return }
            guard let d = json(b), d["type"] as? String == "response_item", let p = d["payload"] as? [String: Any], p["type"] as? String == "message" else { return }
            let ts = d["timestamp"] as? String ?? ""
            if p["role"] as? String == "user" {
                let (human, system) = EchoExport.codexUserParts(p)
                guard !human.isEmpty || !system.isEmpty else { return }
                if m.start.isEmpty { m.start = ts }
                m.end = ts
                if firstUser.isEmpty, !human.isEmpty { firstUser = human.prefix40 }
            } else if !ts.isEmpty, p["role"] as? String == "assistant" { m.end = ts; hasAI = true }
        }
        m.title = !firstUser.isEmpty ? firstUser : m.sid ?? ""
        if firstUser.isEmpty && !hasAI { m.empty = true }
        return m
    }

    /// Codex 改过、起过的名字：session_index.jsonl 每行 {id, thread_name}，同一个会话取最后一行
    static func codexTitles(_ codexDir: URL) -> [String: String] {
        var out: [String: String] = [:]
        try? EchoLines.each(codexDir.appendingPathComponent("session_index.jsonl")) { line in
            guard let d = json(EchoLines.trim(line)), let id = d["id"] as? String, let n = d["thread_name"] as? String, !n.isEmpty else { return }
            out[id] = n
        }
        return out
    }

    /// 扫一遍文件取标题、项目路径、起止时间，规则和 EchoExport 一致（标题：用户改的 > AI 起的 > 第一句话）
    static func read(_ url: URL) throws -> EchoSessionMeta {
        var m = EchoSessionMeta(), custom = "", ai = "", firstUser = "", hasAI = false
        try EchoLines.each(url) { line in
            let b = EchoLines.trim(line)
            if needleTitles.contains(where: { EchoLines.has(b, $0) }) {
                if let d = json(b) {
                    if d["type"] as? String == "custom-title" { custom = d["customTitle"] as? String ?? "" }
                    if d["type"] as? String == "ai-title" { ai = d["aiTitle"] as? String ?? "" }
                }
                return
            }
            guard EchoLines.has(b, needleTs) else { return }
            let isUser = EchoLines.has(b, needleUser)
            guard isUser || EchoLines.has(b, Array("\"type\":\"assistant\"".utf8)) else { return }
            if !isUser { hasAI = true }
            if m.cwd.isEmpty || (isUser && firstUser.isEmpty) || m.start.isEmpty, let d = json(b) {
                if m.cwd.isEmpty { m.cwd = d["cwd"] as? String ?? "" }
                if m.start.isEmpty { m.start = d["timestamp"] as? String ?? "" }
                if isUser, firstUser.isEmpty, let (role, text) = EchoExport.userRole(d), role == "user" { firstUser = text.prefix40 }
            }
            if let ts = value(after: needleTs, in: b) { m.end = ts }
        }
        m.title = !custom.isEmpty ? custom : !ai.isEmpty ? ai : !firstUser.isEmpty ? firstUser : String(url.lastPathComponent.dropLast(6))
        if firstUser.isEmpty && !hasAI { m.empty = true }
        return m
    }

    private static func json(_ b: UnsafeBufferPointer<UInt8>) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(buffer: b)) as? [String: Any]
    }

    /// 取 "key":"值" 里的值（时间戳这类不含引号的短字符串）
    private static func value(after needle: [UInt8], in b: UnsafeBufferPointer<UInt8>) -> String? {
        guard let base = b.baseAddress else { return nil }
        let hit = needle.withUnsafeBufferPointer { memmem(base, b.count, $0.baseAddress!, needle.count) }
        guard let hit else { return nil }
        let start = base.distance(to: hit.assumingMemoryBound(to: UInt8.self)) + needle.count
        var end = start
        while end < b.count, b[end] != UInt8(ascii: "\""), end - start < 64 { end += 1 }
        return String(decoding: UnsafeBufferPointer(rebasing: b[start..<end]), as: UTF8.self)
    }
}

/// iCloud 里只在云端的文件：另一台电脑的备份到这台电脑上常常只是占位，读它要等 iCloud 现下，一个个排着下。
/// 首次打开时几百个这样的文件，列表和总览要等几分钟（11-24 实测）。应用里先跳过，一次全部叫 iCloud 下载，下完再补进来
enum EchoCloud {
    #if TEST
    nonisolated(unsafe) static var fake = Set<String>()   // 测试里当作只在云端的文件
    #endif

    static func isPlaceholder(_ path: String) -> Bool {
        #if TEST
        if fake.contains(path) { return true }
        #endif
        var st = stat()
        return stat(path, &st) == 0 && st.st_flags & UInt32(SF_DATALESS) != 0
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var asked = Set<String>()
    /// 叫 iCloud 下载，同一个文件只叫一次
    static func download(_ paths: [String]) {
        lock.lock(); let new = paths.filter { asked.insert($0).inserted }; lock.unlock()
        for p in new { try? FileManager.default.startDownloadingUbiquitousItem(at: URL(fileURLWithPath: p)) }
    }
}

/// 扫描结果：会话，和只在 iCloud 云端、这次没读的文件
struct EchoScanResult {
    var sessions: [EchoSession] = []
    var waiting: [String] = []
}

/// 列表缓存：路径 → 大小、修改时间、整理出的信息
private struct EchoScanCache: Codable {
    struct Entry: Codable { var stamp: EchoFileStamp; var meta: EchoSessionMeta }
    var entries: [String: Entry] = [:]
}

enum EchoLibrary {
    /// 本机缓存和暂存目录。测试程序（-D TEST）用 ECHO_TEST_DIR（tests/run.sh 给一个跑完就删的临时目录），没给时用临时目录里的「回响测试」，
    /// 免得把测试数据写进回响真实的缓存和「上次的总览」
    static var supportDir: URL {
        #if TEST
        let u = ProcessInfo.processInfo.environment["ECHO_TEST_DIR"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("回响测试")
        #else
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("回响")
        #endif
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// 备份目录下每台电脑的主会话（子代理的会话第一版不显示）。同步执行，放在后台线程调用
    static func scan(backupRoot: URL) -> [EchoSession] { scan(backupRoot: backupRoot, skipCloud: false).sessions }

    private static let scanLock = NSLock()

    /// skipCloud：只在 iCloud 云端、缓存里又没有的先不读，记进 waiting 并叫 iCloud 下载（应用里用；ech 等下完，结果完整）。
    /// 同一时间只扫一遍：打开窗口读列表和备份完更新索引会同时扫，后一个等前一个写好缓存再扫，不重复读
    static func scan(backupRoot: URL, skipCloud: Bool) -> EchoScanResult {
        scanLock.lock(); defer { scanLock.unlock() }
        let fm = FileManager.default
        var cache = EchoScanCache(entries: EchoCache.load("列表", as: EchoScanCache.Entry.self))
        var fresh = EchoScanCache()
        var out: [EchoSession] = []
        // 只跳过名字以「.」开头的，不按系统的隐藏标记跳：备份改名后可能还带着临时文件的隐藏标记（11-21 本会话就这样从列表里消失过）
        func list(_ u: URL, _ keys: [URLResourceKey]? = nil) -> [URL] {
            ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: keys)) ?? []).filter { !$0.lastPathComponent.hasPrefix(".") }
        }
        // 先列出所有会话文件，缓存里没有或变了的并发读（第一次打开时一百多个文件）
        struct Item { let f: URL; let c: URL; let stamp: EchoFileStamp; let moved: [String: String]; var app: EchoSource = .claude }
        var items: [Item] = []
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        for c in list(backupRoot, [.isDirectoryKey]) {
            // Claude：claude/projects/<文件夹编码>/<会话ID>.jsonl。同一个会话在这台电脑的两个文件夹编码下都有时
            // （同步到本机时选了别的文件夹，原来那份备份还在）只留最后写过的那份，旧的那份不会再变
            var newest: [String: Item] = [:], codex: [Item] = []
            for r in EchoLayout.sessionRoots(c) {
                switch r.source {
                case .claude:
                    let moved = EchoMoved.load(r.root.deletingLastPathComponent())   // 挪过文件夹的会话按新文件夹显示
                    for p in list(r.root) {
                        for f in list(p, Array(keys)) where f.pathExtension == "jsonl" {
                            guard let v = try? f.resourceValues(forKeys: keys) else { continue }
                            let it = Item(f: f, c: c, stamp: EchoFileStamp(size: Int64(v.fileSize ?? 0), mtime: v.contentModificationDate?.timeIntervalSince1970 ?? 0), moved: moved)
                            if let o = newest[f.lastPathComponent], o.stamp.mtime >= it.stamp.mtime { continue }
                            newest[f.lastPathComponent] = it
                        }
                    }
                case .codex:
                    // Codex：codex/sessions/年/月/日/rollout-….jsonl
                    let codexMoved = EchoMoved.load(r.root.deletingLastPathComponent())   // 移动过的 Codex 会话（只改了 Codex 的记录）按新文件夹显示
                    let en = fm.enumerator(at: r.root, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
                    for case let f as URL in en?.allObjects ?? [] where f.pathExtension == "jsonl" {
                        guard let v = try? f.resourceValues(forKeys: keys) else { continue }
                        codex.append(Item(f: f, c: c, stamp: EchoFileStamp(size: Int64(v.fileSize ?? 0), mtime: v.contentModificationDate?.timeIntervalSince1970 ?? 0), moved: codexMoved, app: .codex))
                    }
                }
            }
            items += newest.values.sorted { $0.f.path < $1.f.path } + codex
        }
        var titles: [String: [String: String]] = [:]   // 电脑 → Codex 的会话名
        for it in items where it.app == .codex && titles[it.c.path] == nil { titles[it.c.path] = EchoSessionScan.codexTitles(EchoLayout.dir(it.c, .codex)) }
        var waiting: [String] = []
        let metas = EchoParallel.map(items) { it -> EchoSessionMeta? in
            if let e = cache.entries[it.f.path], e.stamp == it.stamp { return e.meta }
            if skipCloud, EchoCloud.isPlaceholder(it.f.path) { return nil }
            switch it.app {
            case .claude: return try? EchoSessionScan.read(it.f)
            case .codex: return try? EchoSessionScan.readCodex(it.f)
            }
        }
        if skipCloud {
            waiting = zip(items, metas).filter { $1 == nil && EchoCloud.isPlaceholder($0.f.path) }.map(\.0.f.path)
            EchoCloud.download(waiting)
        }
        for (it, m) in zip(items, metas) {
            // 在另一台电脑上改过、新的还没下载的：先照缓存里上次的显示，缓存记录不换，下完再读
            let stale = m == nil && skipCloud ? cache.entries[it.f.path] : nil
            guard var meta = m ?? stale?.meta else { continue }
            fresh.entries[it.f.path] = stale ?? .init(stamp: it.stamp, meta: meta)
            if meta.start.isEmpty || meta.sub == true || meta.empty == true { continue }   // 空会话（没有你的消息也没有 AI 回复）、Codex 的子代理会话不列
            let sid = meta.sid ?? String(it.f.lastPathComponent.dropLast(6))
            if let cwd = it.moved[sid] { meta.cwd = cwd }
            if it.app == .codex, let t = titles[it.c.path]?[sid] { meta.title = t }
            out.append(EchoSession(url: it.f, sessionId: sid, computer: it.c.lastPathComponent, size: it.stamp.size, meta: meta, app: it.app))
        }
        cache = fresh
        EchoCache.save("列表", cache.entries)
        return EchoScanResult(sessions: EchoMerge.apply(out), waiting: waiting)   // 几台电脑上的同一个会话只留一份
    }

    /// 多级目录（规范「组件」目录树）：第一级是大目录（~/Desktop/项目代码、~/伙伴云NAS/客户文档 这一级，跳过 Desktop 这类外层），
    /// 下面按真实目录一级级往下；以「.」开头的目录（.worktrees、.claude）算进它的上一级。每一级各占一行
    static func dirTree(_ sessions: [EchoSession]) -> [EchoDir] {
        final class Node {
            let path: String, name: String
            var kids: [String: Node] = [:], sessions: [EchoSession] = []
            init(_ path: String, _ name: String) { self.path = path; self.name = name }
        }
        var roots: [String: Node] = [:]
        for s in sessions {
            let (under, comps) = EchoPath.parts(s.projectPath)
            let base = under ? NSHomeDirectory() : ""
            let head = comps.count >= 2 ? 2 : comps.count
            let rootPath = base + "/" + comps.prefix(head).joined(separator: "/")
            let root = roots[rootPath] ?? Node(rootPath, comps.prefix(head).last ?? "~")
            roots[rootPath] = root
            var node = root, path = rootPath
            for c in comps.dropFirst(head) {
                path += "/" + c
                let next = node.kids[c] ?? Node(path, c)
                node.kids[c] = next
                node = next
            }
            node.sessions.append(s)
        }
        let byEnd: (EchoSession, EchoSession) -> Bool = { ($0.endDate ?? .distantPast) > ($1.endDate ?? .distantPast) }
        // 每一级各占一行（「示例客户-面料 / 11.06 生产手册」这种应该两层，不合成一行）
        func build(_ n: Node, top: Bool) -> EchoDir {
            EchoDir(path: n.path, name: EchoPath.alias[n.path] ?? n.name,
                    children: n.kids.values.map { build($0, top: false) }.sorted { ($0.last ?? .distantPast) > ($1.last ?? .distantPast) },
                    sessions: n.sessions.sorted(by: byEnd))
        }
        return roots.values.map { build($0, top: true) }.sorted { ($0.last ?? .distantPast) > ($1.last ?? .distantPast) }
    }
}

/// 左栏目录的手动顺序：拖动排好的顺序记在本机，每一级一个列表，按目录路径记。组名：顶层目录「/」，子目录用上一级目录的路径。
/// 没排过的（新出现的）按最近用过排在前面，排过的跟在后面按记的顺序。会话不排，只按最近用过
enum EchoOrder {
    static func arrange(_ dirs: [EchoDir], _ order: [String: [String]], group: String = "/") -> [EchoDir] {
        sorted(dirs, order[group], key: \.path).map { d in
            EchoDir(path: d.path, name: d.name, children: arrange(d.children, order, group: d.path), sessions: d.sessions)
        }
    }

    static func sorted<T>(_ items: [T], _ keys: [String]?, key: (T) -> String) -> [T] {
        guard let keys, !keys.isEmpty else { return items }
        let pos = Dictionary(keys.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return items.filter { pos[key($0)] == nil } + items.filter { pos[key($0)] != nil }.sorted { pos[key($0)]! < pos[key($1)]! }
    }

    /// 只重排一级，其余原样：拖完排序时用，不用把整棵树按全部顺序再排一遍。只往这一级所在的那条路径上走
    static func apply(_ dirs: [EchoDir], group: String, keys: [String]) -> [EchoDir] {
        if group == "/" { return sorted(dirs, keys, key: \.path) }
        return dirs.map { d in
            if d.path == group { return EchoDir(path: d.path, name: d.name, children: sorted(d.children, keys, key: \.path), sessions: d.sessions) }
            let base = d.path.hasSuffix("/") ? d.path : d.path + "/"
            guard group.hasPrefix(base) else { return d }
            return EchoDir(path: d.path, name: d.name, children: apply(d.children, group: group, keys: keys), sessions: d.sessions)
        }
    }

    /// 把 moving 这几项挪到 target 前面（after 为真时后面），其余相对顺序不变；返回整组新顺序
    static func move(_ keys: [String], moving: [String], to target: String, after: Bool) -> [String] {
        let set = Set(moving)
        guard !set.contains(target) else { return keys }
        var rest = keys.filter { !set.contains($0) }
        guard let i = rest.firstIndex(of: target) else { return keys }
        rest.insert(contentsOf: keys.filter { set.contains($0) }, at: after ? i + 1 : i)
        return rest
    }
}

/// 左栏日期筛选的值：一个字符串，空是全部时间（键见 range）；都按会话最后用过的时间算。面板在 EchoDateFilter.swift
enum EchoDateFilter {
    /// 快捷选项，一项一行
    static let recent = ["", "d1", "y1", "d7", "d30", "d90"]

    /// 「今天」从今天 0 点起，「昨天」是昨天 0 点到今天 0 点，「最近 7 天」含今天共 7 天；月份是那个月 1 号 0 点到下个月 1 号
    static func range(_ key: String, now: Date = Date()) -> Range<Date>? {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        if key == "y1", let from = cal.date(byAdding: .day, value: -1, to: today) { return from..<today }
        if key.hasPrefix("d"), let n = Int(key.dropFirst()), let from = cal.date(byAdding: .day, value: 1 - n, to: today) {
            return from..<Date.distantFuture
        }
        if let (y, m) = month(key), let from = cal.date(from: DateComponents(year: y, month: m, day: 1)),
           let to = cal.date(byAdding: .month, value: 1, to: from) {
            return from..<to
        }
        return nil
    }

    static func monthKey(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month], from: d)
        return monthKey(c.year ?? 0, c.month ?? 0)
    }
    static func monthKey(_ y: Int, _ m: Int) -> String { String(format: "m%04d-%02d", y, m) }

    static func month(_ key: String) -> (Int, Int)? {
        guard key.hasPrefix("m") else { return nil }
        let p = key.dropFirst().split(separator: "-").compactMap { Int($0) }
        return p.count == 2 ? (p[0], p[1]) : nil
    }

    static func title(_ key: String) -> String {
        if key.isEmpty { return "全部时间" }
        if key == "d1" { return "今天" }
        if key == "y1" { return "昨天" }
        if key.hasPrefix("d") { return "最近 \(key.dropFirst()) 天" }
        if let (y, m) = month(key) { return "\(y)年\(m)月" }
        return key
    }

    /// 筛选按钮上写的：近 30 天、今天、全部时间、2026年10月（把近 30 天的文字显示出来）
    static func short(_ key: String) -> String {
        key.hasPrefix("d") && key != "d1" ? "近 \(key.dropFirst()) 天" : title(key)
    }

    /// 打开窗口时默认的：近 30 天
    static let initial = "d30"
}

/// 菜单栏上的文字和挑哪几个会话（界面在 EchoMenuBar.swift）
enum EchoMenuText {
    /// 一个窗口：是不是提示框、带不带标题栏、是不是普通层、显示着或缩到了程序坞
    struct Window { var panel: Bool; var titled: Bool; var normal: Bool; var shown: Bool }

    /// 算不算开着回响的窗口：浏览、设置、首次设置这类带标题栏的普通窗口，显示着或缩到了程序坞；提示框、菜单不算
    static func hasWindow(_ windows: [Window]) -> Bool {
        windows.contains { !$0.panel && $0.titled && $0.normal && $0.shown }
    }

    /// 状态行：和浏览窗口左下角说的是同一件事，备份失败时写出原因
    /// indexing：备份拷完了在更新索引；cloud：在等 iCloud 下载的文件数（见 EchoCloud）
    static func statusText(running: Bool, done: Int, total: Int, error: String?, failures: Int,
                    staleDays: Int?, cleanupDays: Int?, last: Date?, indexing: Bool = false, cloud: Int = 0) -> String {
        if running, indexing { return "正在更新索引…" }
        if running { return total > 0 ? "正在备份 \(done)/\(total)" : "正在备份…" }
        if let error { return "备份失败：" + (error.count > 40 ? String(error.prefix(40)) + "…" : error) }
        if failures > 0 { return "\(failures) 个文件备份失败" }
        if cloud > 0 { return "正在从 iCloud 下载 \(cloud) 个文件" }
        if let n = staleDays { return "已 \(n) 天未备份" }
        if let n = cleanupDays { return "Claude Code 会删除 \(n) 天前的会话" }
        if let last { return "上次备份：" + EchoTime.short(last) }
        return "尚未备份"
    }

    /// 今天开始的会话有几个（各台电脑的都算）
    static func todayCount(_ list: [EchoSession], now: Date = Date()) -> Int {
        list.filter { EchoTime.parse($0.meta.start).map { Calendar.current.isDate($0, inSameDayAs: now) } ?? false }.count
    }

    /// 最近用过的 5 个会话
    static func recent(_ list: [EchoSession], limit: Int = 5) -> [EchoSession] {
        Array(list.filter { $0.endDate != nil }.sorted { $0.endDate! > $1.endDate! }.prefix(limit))
    }

    static func title(_ s: EchoSession) -> String {
        let t = s.displayTitle
        return t.count > 36 ? String(t.prefix(36)) + "…" : t
    }
}
