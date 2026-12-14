// 命令行工具 ech（需求 需求文档/版本需求/v0.9.0-ech命令和skill.html，按时间列会话的改动见 v0.17.0-ech周报摘要.html）：和应用同一个程序，用 ech 这个名字调用时走这里，不开窗口。
// 查询命令只读备份、本机索引和总览数据；backup 和回响的「立即备份」同一套；mv 和左栏目录右键「改名」同一套。输出纯文本，给各家 AI 读，--json 给脚本用。
import Foundation

enum EchoCLI {
    /// 用 ech 这个名字调用（~/.local/bin/ech 指向应用里的程序）
    static var isCLI: Bool { (CommandLine.arguments.first.map { ($0 as NSString).lastPathComponent } ?? "") == "ech" }

    /// 一次输出最多多少字，超出分页
    static let pageChars = 8000

    struct Args {
        var cmd = ""
        var pos: [String] = []
        var opt: [String: String] = [:]
        var flags = Set<String>()
        init(_ a: [String]) {
            var i = 0
            while i < a.count {
                let x = a[i]
                if x.hasPrefix("--") {
                    let k = String(x.dropFirst(2))
                    if let eq = k.firstIndex(of: "=") { opt[String(k[..<eq])] = String(k[k.index(after: eq)...]) }
                    else if EchoCLI.flagNames.contains(k) { flags.insert(k) }
                    else if i + 1 < a.count { opt[k] = a[i + 1]; i += 1 }
                } else if x == "-h" { flags.insert("help") }
                else if cmd.isEmpty { cmd = x } else { pos.append(x) }
                i += 1
            }
        }
        var page: Int { max(1, Int(opt["page"] ?? "1") ?? 1) }
    }

    struct Fail: Error { let text: String }

    /// 返回退出码；输出写到标准输出，出错写到标准错误
    static func main(_ argv: [String]) -> Int32 {
        // 终端里设了别的时区（TZ）时不跟它走：总览数据按天分用的是系统时区，ech backup、ech index 重算时要和回响算的一样
        if getenv("TZ") != nil { unsetenv("TZ"); NSTimeZone.resetSystemTimeZone() }
        let a = Args(argv)
        do {
            var out: String
            switch a.cmd {
            case "", "help": out = help
            case "version", "-v": out = "ech \(appVersion ?? "开发版")"
            case "search": out = try search(a)
            case "list": out = try list(a)
            case "segments": out = try segments(a)
            case "read": out = try read(a)
            case "context": out = try context(a)
            case "resume": out = try resume(a)
            case "mv": out = try mv(a)
            case "backup": out = try backup(a)
            case "index": out = try index()
            case "schema": out = try schema(a)
            case "install-skill": out = try installSkill()
            default: throw Fail(text: "没有「\(a.cmd)」这个命令，运行 ech help 查看用法")
            }
            if a.flags.contains("help") { out = help }
            if !a.flags.contains("json"), !a.flags.contains("help"), let n = staleNotice(a.cmd) { out += "\n\n" + n }
            if !a.flags.contains("json"), let n = skillNotice() { out += "\n\n" + n }
            print(out)
            return 0
        } catch let e as Fail {
            FileHandle.standardError.write((e.text + "\n").data(using: .utf8)!)
            return 1
        } catch {
            FileHandle.standardError.write((error.localizedDescription + "\n").data(using: .utf8)!)
            return 1
        }
    }

    /// 用法说明从 commands 生成：每条命令一行用法、一行说明，和 ech schema 是同一份
    static var help: String {
        var out = ["ech：查回响备份里的会话（只读），和备份"]
        for c in commands {
            var usage = "  ech " + (c["command"] as? String ?? "")
            for x in c["args"] as? [[String: Any]] ?? [] {
                let n = x["name"] as? String ?? ""
                usage += x["required"] as? Bool == true ? " <\(n)>" : " [\(n)]"
            }
            for o in c["options"] as? [[String: Any]] ?? [] {
                let n = o["name"] as? String ?? ""
                if n == "--page" || n == "--json" { continue }   // 各命令都有的，写在最后
                usage += o["flag"] as? Bool == true ? " [\(n)]" : " [\(n) \(o["arg"] as? String ?? "值")]"
            }
            out.append(usage)
            out.append("      " + (c["summary"] as? String ?? ""))
        }
        out.append("""
        日期写 2026-11-16、2026/11/16、11-16（今年），或 7d（最近 7 天，含今天），按北京时间、含两头。
        <会话> 写会话 ID（前 8 位就够）或备份文件路径；search、segments、list 的每一条都带引用，复制给 read 就行。输出超过 \(pageChars) 字时分页，加 --page 2 看下一页；加 --json 输出 JSON，里面的时间都是北京时间（+08:00）。
        """)
        return out.joined(separator: "\n")
    }

    /// 不带值的参数（--json、--tools…）：commands 里标了 flag 的，加上 --help
    static let flagNames: Set<String> = {
        var out: Set<String> = ["help"]
        for c in commands { for o in c["options"] as? [[String: Any]] ?? [] where o["flag"] as? Bool == true { out.insert(String((o["name"] as? String ?? "").dropFirst(2))) } }
        return out
    }()

    // MARK: 公共

    /// 应用的包：ech 是指向应用里程序的替身，顺着找回去
    static var appBundle: URL? {
        guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let app = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return app.pathExtension == "app" ? app : nil
    }

    static var appVersion: String? {
        guard let app = appBundle, let d = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return d["CFBundleShortVersionString"] as? String
    }

    static func openIndex() throws -> EchoDB {
        guard FileManager.default.fileExists(atPath: EchoIndex.url.path) else {
            throw Fail(text: "还没有索引：先运行 ech backup（或打开回响备份一次）")
        }
        return try EchoIndex.open(readonly: true)
    }

    /// 11-22 14:03（北京时间）
    static func hm(_ ts: String) -> String {
        guard let t = EchoTime.fastEpoch(ts) else { return "" }
        return bj(Date(timeIntervalSince1970: t), "MM-dd HH:mm")
    }

    static func bj(_ d: Date, _ fmt: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN"); f.timeZone = TimeZone(identifier: "Asia/Shanghai"); f.dateFormat = fmt
        return f.string(from: d)
    }

    /// JSON 里的时间统一写成北京时间：2026-11-22T14:03:05+08:00。认不出的原样返回
    static func iso(_ ts: String) -> String {
        guard let d = EchoTime.parse(ts) else { return ts }
        return iso(d.timeIntervalSince1970)
    }

    static func iso(_ t: Double) -> String { bj(Date(timeIntervalSince1970: t), "yyyy-MM-dd'T'HH:mm:ssxxx") }

    static func indexHead(_ db: EchoDB) -> String {
        EchoIndex.updated(db).map { "索引更新于 " + bj($0, "M月d日 HH:mm") } ?? "索引还没建好"
    }

    /// 超过一页的切开：按行切，最后一行写还剩多少、下一页怎么看
    static func paged(_ text: String, _ a: Args, _ again: String) -> String {
        var pages: [String] = [], cur = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if cur.count + line.count + 1 > pageChars, !cur.isEmpty { pages.append(cur); cur = "" }
            cur += (cur.isEmpty ? "" : "\n") + line
        }
        pages.append(cur)
        let p = min(a.page, pages.count)
        var out = pages[p - 1]
        if p < pages.count {
            let rest = pages[p...].reduce(0) { $0 + $1.count }
            out += "\n\n（第 \(p)/\(pages.count) 页，还有 \(rest) 字：\(again) --page \(p + 1)）"
        }
        return out
    }

    static func json(_ v: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys]) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }

    static func shell(_ args: [String]) -> String {
        args.map { $0.contains(where: { " \"'".contains($0) }) ? "\"\($0)\"" : $0 }.joined(separator: " ")
    }

    // MARK: 日期参数

    /// --since、--until → 北京时间的日期范围（含两头）。日期写 2026-11-16、2026/11/16、11-16（今年），
    /// 相对时间写 7d（最近 7 天，含今天）；不写 --since 时是最近 7 天，不写 --until 时到今天
    static func dayRange(_ since: String?, _ until: String?) throws -> (String, String) {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let today = cal.startOfDay(for: Date())
        func key(_ d: Date) -> String { bj(d, "yyyy-MM-dd") }
        func day(_ s: String, _ name: String) throws -> Date {
            if s.hasSuffix("d"), let n = Int(s.dropLast()), n > 0 { return cal.date(byAdding: .day, value: 1 - n, to: today)! }
            if let d = parseDay(s, cal) { return d }
            throw Fail(text: "\(name) 看不懂「\(s)」：写 2026-11-16、2026/11/16、11-16，或 7d（最近 7 天）")
        }
        let from = try since.map { try day($0, "--since") } ?? cal.date(byAdding: .day, value: -6, to: today)!
        let to = try until.map { try day($0, "--until") } ?? today
        guard from <= to else { throw Fail(text: "--since 晚于 --until") }
        return (key(from), key(to))
    }

    /// 北京时间某一天的开头（nextDay 时是第二天的开头）写成 UTC 时间「2026-11-15T16:00:00」，和索引里各行的时间按字符串比
    static func utcBound(_ day: String, nextDay: Bool) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        var d = parseDay(day, cal) ?? Date()
        if nextDay { d = cal.date(byAdding: .day, value: 1, to: d) ?? d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.string(from: d)
    }

    /// --project：比对会话文件夹的路径和项目的写法（code/NAS、客户文档/示例客户），search 和 list 同一个
    static func projectMatches(_ cwd: String, _ word: String) -> Bool {
        cwd.contains(word) || EchoStats.projectPath(cwd).contains(word)
    }

    /// 2026-11-16、2026/11/16、20261116、11-16（不写年份：今年的这一天；这一天还没到就是去年的，1 月里写 12-28 指的是刚过去的那个）
    static func parseDay(_ s: String, _ cal: Calendar, now: Date = Date()) -> Date? {
        var p = s.split(whereSeparator: { $0 == "-" || $0 == "/" || $0 == "." }).compactMap { Int($0) }
        if p.count == 1, s.count == 8, let n = Int(s) { p = [n / 10000, n / 100 % 100, n % 100] }
        let noYear = p.count == 2
        if noYear { p.insert(cal.component(.year, from: now), at: 0) }
        guard p.count == 3, (1...12).contains(p[1]), (1...31).contains(p[2]) else { return nil }
        guard let d = cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) else { return nil }
        if noYear, d > now { return cal.date(from: DateComponents(year: p[0] - 1, month: p[1], day: p[2])) }
        return d
    }

    // MARK: search

    static func search(_ a: Args) throws -> String {
        let q = a.pos.joined(separator: " ").trimmed
        guard !q.isEmpty else { throw Fail(text: "用法：ech search <关键词>") }
        // 先把本机原记录新写的追进共享索引（十几毫秒），刚聊的不用等备份就找得到
        if EchoPrefs.enabledSources.contains(where: { $0.0.caps.supportsSharedIndex }) { _ = try? EchoShared.catchUp() }
        let db = try openIndex()
        let limit = Int(a.opt["limit"] ?? "20") ?? 20
        let from = try a.opt["since"].map { utcBound(try dayRange($0, $0).0, nextDay: false) }
        let until = try a.opt["until"].map { utcBound(try dayRange($0, $0).0, nextDay: true) }
        var files: Set<Int>?
        if let p = a.opt["project"] {
            var ids = Set<Int>()
            try db.rows("SELECT id, cwd FROM files") { if projectMatches($0.text(1), p) { ids.insert($0.int(0)) } }
            files = ids
        }
        if let k = a.opt["session"] {   // 只在这个会话里搜
            let f = try resolve(db, k)
            files = (files ?? [f.fid]).intersection([f.fid])
        }
        // 默认只找对话（我说的、回顾、阶段总结、AI 回的）；--tools 连工具调用和命令一起找
        var hits = try EchoIndex.search(db, q, limit: limit, app: a.opt["agent"], files: files, from: from, until: until,
                                        roles: a.flags.contains("tools") ? nil : ["我", "回顾", "总结", "AI"])
        // 从这里分出来的会话：原会话分支那一轮之后的不出现
        let cut = hits.count
        hits = hits.filter { h in EchoBranch.limit(for: h.sid).map { h.line <= $0 } ?? true }
        let hidden = cut - hits.count
        let anchor = EchoIndex.anchor(q)
        typealias Hit = EchoIndex.Hit
        let mods = modules(db)
        let segQ = try db.prepare("SELECT n, l0, l1 FROM segs WHERE fid=? AND l0<=? ORDER BY n DESC LIMIT 1")
        let near = try db.prepare("SELECT role, text FROM lines WHERE fid=? AND line<? ORDER BY line DESC LIMIT 1")
        let after = try db.prepare("SELECT role, text FROM lines WHERE fid=? AND line>? ORDER BY line LIMIT 1")
        func seg(_ h: Hit) throws -> (Int, [String]) {
            try segQ.bind([h.fid, h.line])
            guard try segQ.step() else { return (1, []) }
            return (segQ.int(0), try segVersions(db, fid: h.fid, l0: segQ.int(1), l1: segQ.int(2), mods))
        }
        func around(_ st: EchoStmt, _ h: Hit) throws -> String? {
            try st.bind([h.fid, h.line]); return try st.step() ? "\(st.text(0))：" + EchoIndex.snippet(st.text(1), around: "", before: 30, after: 30) : nil
        }
        func cutAt(_ h: Hit) -> String { EchoIndex.snippet(h.text, around: anchor, before: 60, after: 60) }
        if a.flags.contains("json") {
            return json(try hits.map { h -> [String: Any] in
                let (n, v) = try seg(h)
                return ["ref": "\(short(h.sid))#\(n)", "session": h.sid, "title": h.title, "computer": h.computer, "app": h.app, "seg": n, "versions": v, "line": h.line, "role": h.role, "ts": iso(h.ts), "text": cutAt(h)]
            })
        }
        guard !hits.isEmpty else { return indexHead(db) + "\n没有找到「\(q)」。" + (EchoIndex.attachShared(db) ? "" : "今天刚聊的内容要先运行 ech backup。") + (hidden > 0 ? "（分支之后的内容不显示）" : "") }
        var out = [indexHead(db) + "，找到 \(hits.count) 处" + (hits.count == limit ? "（只列最近 \(limit) 处，加 --limit 看更多）" : "")]
        var order: [Int] = [], groups: [Int: [Hit]] = [:]
        for h in hits { if groups[h.fid] == nil { order.append(h.fid) }; groups[h.fid, default: []].append(h) }
        for fid in order {
            let g = groups[fid]!, f = g[0]
            out.append("\n■ \(f.title.isEmpty ? "（还没备份）" : f.title) · \(f.computer) · \(EchoSource(rawValue: f.app)?.title ?? f.app) · \(short(f.sid))")
            for h in g {
                let (n, v) = try seg(h)
                out.append("  \(short(h.sid))#\(n)\(v.isEmpty ? "" : "（\(versText(v))）") \(hm(h.ts)) 第 \(h.line) 行")
                if let b = try around(near, h) { out.append("    · " + b) }
                out.append("    ▶ \(h.role)：" + cutAt(h))
                if let b = try around(after, h) { out.append("    · " + b) }
            }
        }
        if hidden > 0 { out.append("\n（分支之后的内容不显示）") }
        out.append("\n读某一段：ech read <会话>#<段号>，比如 ech read \(short(hits[0].sid))#\(try seg(hits[0]).0)")
        return paged(out.joined(separator: "\n"), a, shell(["ech", "search"] + a.pos))
    }

    // MARK: 会话

    /// 引用：「会话 ID 前 8 位」「会话#段号」「会话#L起-止」，会话也可以写备份文件路径。拆成会话和后半截
    static func splitRef(_ ref: String) -> (String, String?) {
        guard let i = ref.lastIndex(of: "#") else { return (ref, nil) }
        return (String(ref[..<i]), String(ref[ref.index(after: i)...]))
    }

    /// 这次命令读的是哪个会话（resolve 记下），提示备份旧了时用
    nonisolated(unsafe) static var resolved: (sid: String, computer: String)?

    /// 读的是备份：本机的会话在上次备份之后又有新内容时提醒一句，要查到先 ech backup。
    /// search、list 说有几个会话；segments、read、context 只在读的这个会话有新内容时说。只比原会话的大小和修改时间
    static func staleNotice(_ cmd: String) -> String? {
        guard ["search", "list", "segments", "read", "context"].contains(cmd) else { return nil }
        // search 找接入共享索引的本机来源时查之前已经追上了，只提还没备份的其他来源会话
        let sources = cmd == "search" && (try? EchoShared.open(readonly: true)) != nil ? EchoPrefs.enabledSources.filter { !$0.0.caps.supportsSharedIndex } : EchoPrefs.enabledSources
        let pending = EchoBackup.pending(sources)
        guard let latest = pending.map(\.changed).max() else { return nil }
        if cmd == "search" || cmd == "list" {
            return "（本机有 \(pending.count) 个会话在上次备份之后又有新内容，最近写到 \(bj(latest, "M月d日 HH:mm"))，这里查不到：先运行 ech backup）"
        }
        guard let r = resolved, r.computer == EchoPrefs.computerName, let mine = pending.first(where: { $0.sid == r.sid }) else { return nil }
        return "（这个会话在上次备份之后又有新内容，写到 \(bj(mine.changed, "M月d日 HH:mm"))，这里读到的是旧的：先运行 ech backup）"
    }

    /// 会话 ID 前缀或备份文件路径 → 索引里的文件
    static func resolve(_ db: EchoDB, _ key: String) throws -> (fid: Int, path: String, title: String, sid: String, computer: String) {
        var found: [(Int, String, String, String, String)] = []
        var k = splitRef(key).0, computer: String?
        // 会话@电脑名：同一个会话在两台电脑上分叉了，指定用哪台的（一份包含另一份时扫列表已只留一份，见 EchoMerge）
        if !k.hasPrefix("/"), !k.hasPrefix("~"), let at = k.lastIndex(of: "@") { computer = String(k[k.index(after: at)...]); k = String(k[..<at]) }
        try db.rows("SELECT id, path, title, sid, computer FROM files WHERE sid LIKE ? OR path = ? LIMIT 10", [k + "%", (k as NSString).expandingTildeInPath]) {
            found.append(($0.int(0), $0.text(1), $0.text(2), $0.text(3), $0.text(4)))
        }
        if let computer { found = found.filter { $0.4 == computer } }
        if found.isEmpty { throw Fail(text: "没找到会话「\(key)」：写会话 ID（前 8 位就够）或备份文件路径；今天新开的会话要先 ech backup") }
        if found.count > 1, Set(found.map(\.3)).count == 1 {
            throw Fail(text: "「\(key)」在几台电脑上各有新内容（分叉了），写成 会话@电脑名：\n" + found.map { "  \(short($0.3))@\($0.4)  \($0.2)" }.joined(separator: "\n"))
        }
        if found.count > 1 { throw Fail(text: "「\(key)」对上了几个会话，写长一点：\n" + found.map { "  \($0.3)  \($0.2)" }.joined(separator: "\n")) }
        resolved = (found[0].3, found[0].4)
        return found[0]
    }

    /// 一段：段号、起止行、起止时间、怎么分出来的、这一段做了什么、这一段里提交的版本。ech segments、ech list --detail、ech search 都从这里取，写法同一套
    struct Seg { var n: Int; var l0: Int; var l1: Int; var t0: String; var t1: String; var kind: String; var head: String; var versions: [String] }

    static func loadSegs(_ db: EchoDB, fid: Int, _ mods: Set<String>) throws -> [Seg] {
        var out: [Seg] = []
        try db.rows("SELECT n, l0, l1, t0, t1, kind, head FROM segs WHERE fid=? ORDER BY n", [fid]) { s in
            out.append(Seg(n: s.int(0), l0: s.int(1), l1: s.int(2), t0: s.text(3), t1: s.text(4), kind: s.text(5), head: s.text(6), versions: []))
        }
        for i in out.indices { out[i].versions = try segVersions(db, fid: fid, l0: out[i].l0, l1: out[i].l1, mods) }
        return out
    }

    /// 一段里提交的版本：索引里这几行之间做的提交，写法和 ech list 的同一套（versionNames）
    static func segVersions(_ db: EchoDB, fid: Int, l0: Int, l1: Int, _ mods: Set<String>) throws -> [String] {
        var cs: [(subject: String, repo: String)] = []
        try db.rows("SELECT subject, dir FROM commits WHERE fid=? AND line BETWEEN ? AND ? ORDER BY line", [fid, l0, l1]) { cs.append((subject: $0.text(0), repo: EchoStats.repoProject($0.text(1)))) }
        return versionNames(cs, mods)
    }

    /// 一段写成文字：一行引用、行号、时间、版本，下一行这一段做了什么
    static func segText(_ s: Seg, sid: String, indent: String) -> [String] {
        var out = ["\(indent)\(short(sid))#\(s.n)  第 \(s.l0)–\(s.l1) 行  \(hm(s.t0)) 至 \(hm(s.t1))  \(s.kind)" + (s.versions.isEmpty ? "" : "  版本 " + versText(s.versions))]
        if !s.head.isEmpty { out.append(indent + "  " + s.head) }
        return out
    }

    static func segJSON(_ s: Seg, sid: String) -> [String: Any] {
        ["n": s.n, "ref": "\(short(sid))#\(s.n)", "l0": s.l0, "l1": s.l1, "t0": iso(s.t0), "t1": iso(s.t1), "kind": s.kind, "head": s.head, "versions": s.versions]
    }

    static func segments(_ a: Args) throws -> String {
        guard let key = a.pos.first else { throw Fail(text: "用法：ech segments <会话>") }
        let db = try openIndex()
        let f = try resolve(db, key)
        var list = try loadSegs(db, fid: f.fid, modules(db))
        let lim = EchoBranch.limit(for: f.sid)
        if let lim { list = list.filter { $0.l0 <= lim }.map { var s = $0; s.l1 = min(s.l1, lim); return s } }
        if a.flags.contains("json") { return json(["session": f.sid, "title": f.title, "segs": list.map { segJSON($0, sid: f.sid) }]) }
        var out = ["\(f.title) · \(f.computer) · \(short(f.sid))，\(list.count) 段（\(indexHead(db))）"]
        for s in list { out += segText(s, sid: f.sid, indent: "  ") }
        if lim != nil { out.append("  （分支之后的内容不显示）") }
        out.append("\n读某一段：ech read \(short(f.sid))#<段号>")
        return paged(out.joined(separator: "\n"), a, shell(["ech", "segments", key]))
    }

    // MARK: resume

    /// 恢复命令：和回响右键「复制恢复命令」一样。原会话在另一台电脑上、或本机已被清理时说清楚，提示先在回响里「同步到本机」
    static func resume(_ a: Args) throws -> String {
        guard let key = a.pos.first else { throw Fail(text: "用法：ech resume <会话>") }
        let db = try openIndex()
        let f = try resolve(db, key)
        var app = EchoSource.claude, cwd = ""
        try db.rows("SELECT app, cwd FROM files WHERE id=?", [f.fid]) { app = EchoSource(rawValue: $0.text(0)) ?? .claude; cwd = $0.text(1) }
        let cmd = EchoResume.command(app, cwd: cwd, id: f.sid)
        let local = f.computer == EchoPrefs.computerName
        let gone = local && app.caps.canSyncLocal && EchoRestore.existing(f.sid, app: app) == nil
        let note = !local
            ? (app.caps.canSyncLocal ? "这个会话在 \(f.computer) 上：在那台电脑上运行，或在回响左栏右键这个会话「恢复会话…」" : "这个会话在 \(f.computer) 上：在那台电脑上运行")
            : gone ? "原会话已被清理，本机只剩回响的备份：先在回响左栏右键这个会话「恢复会话…」" : ""
        if a.flags.contains("json") { return json(["session": f.sid, "title": f.title, "computer": f.computer, "cwd": cwd, "command": cmd, "ready": note.isEmpty, "note": note]) }
        return ["\(f.title) · \(f.computer) · \(short(f.sid))", cmd, note].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // MARK: read

    static func read(_ a: Args) throws -> String {
        guard let key = a.pos.first else { throw Fail(text: "用法：ech read <会话>[#段号 | #L起-止]") }
        let db = try openIndex()
        let f = try resolve(db, key)
        var lo = 0, hi = Int.max, label = ""
        // 段号、行号可以写在引用里（ce57ce36#21、ce57ce36#L1200-1500），也可以写成第二个参数
        var which = splitRef(key).1 ?? (a.pos.count > 1 ? a.pos[1] : nil)
        if let w = which, w.hasPrefix("L") { which = String(w.dropFirst()) }
        if let w = which, w.contains("-") {
            let p = w.split(separator: "-").compactMap { Int($0) }
            guard p.count == 2 else { throw Fail(text: "行号写成 起-止，比如 1200-1500") }
            (lo, hi, label) = (p[0], p[1], "第 \(p[0])–\(p[1]) 行")
        } else {
            let st = try db.prepare(which == nil ? "SELECT n, l0, l1 FROM segs WHERE fid=? ORDER BY n DESC LIMIT 1" : "SELECT n, l0, l1 FROM segs WHERE fid=? AND n=?")
            try st.bind(which == nil ? [f.fid] : [f.fid, Int(which!) ?? -1])
            guard try st.step() else { throw Fail(text: "没有第 \(which ?? "") 段：ech segments \(short(f.sid)) 看有几段") }
            lo = st.int(1)
            label = "第 \(st.int(0)) 段"
            // 段的终点延到下一段开始前，段尾的工具输出、回复都带上
            let nx = try db.prepare("SELECT l0 FROM segs WHERE fid=? AND n=?")
            try nx.bind([f.fid, st.int(0) + 1])
            hi = try nx.step() ? nx.int(0) - 1 : Int.max
        }
        return try render(f, lo, hi, label, a, again: ["ech", "read"] + a.pos)
    }

    /// 续上一个会话：最近一次压缩的阶段总结和之后的全部对话，和 Claude Code 续这个会话时读进去的一样；没压缩过的从头读
    static func context(_ a: Args) throws -> String {
        guard let key = a.pos.first else { throw Fail(text: "用法：ech context <会话> [<轮次>]") }
        let db = try openIndex()
        let f = try resolve(db, key)
        if a.pos.count > 1 { return try branchContext(db, f, a) }
        let lim = EchoBranch.limit(for: f.sid) ?? Int.max
        var lo = 0, label = "从头"
        try db.rows("SELECT n, l0 FROM segs WHERE fid=? AND kind='压缩' AND l0<=? ORDER BY n DESC LIMIT 1", [f.fid, lim]) { lo = $0.int(1); label = "第 \($0.int(0)) 段起（最近一次压缩之后）" }
        // 先给最近一条回顾：Claude 写的做到哪、下一步，最快接上
        var recap = ""
        try db.rows("SELECT ts, text FROM lines WHERE fid=? AND role='回顾' AND line<=? ORDER BY line DESC LIMIT 1", [f.fid, lim]) { recap = "最近一次回顾（\(hm($0.text(0)))）：" + $0.text(1) }
        let body = try render(f, lo, Int.max, label, a, again: ["ech", "context"] + a.pos)
        if recap.isEmpty || a.flags.contains("json") || a.page > 1 { return body }
        let lines = body.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        return lines[0] + "\n" + recap + "\n" + (lines.count > 1 ? lines[1] : "")
    }

    /// 从这里分支：ech context <会话> <轮次>，只读到这一轮为止，写成压缩后摘要的样子（EchoBranch.context）。
    static func branchContext(_ db: EchoDB, _ f: (fid: Int, path: String, title: String, sid: String, computer: String), _ a: Args) throws -> String {
        guard var n = Int(a.pos[1]), n > 0 else { throw Fail(text: "轮次写数字：ech context <会话> <轮次>") }
        let c = try EchoExport.conversation(URL(fileURLWithPath: f.path), computer: f.computer)
        let total = EchoBranch.userCount(c.turns)
        guard n <= total else { throw Fail(text: "这个会话只有 \(total) 轮") }
        // 自己就是分出来的、原会话又被问到更后面的轮次：最多到分支那一轮
        if let lim = EchoBranch.limit(for: f.sid) { n = min(n, c.turns.filter { $0.role == .user && $0.line <= lim }.count) }
        guard let r = EchoBranch.turnRange(c.turns, n) else { throw Fail(text: "这个会话只有 \(total) 轮") }
        var cwd = "", commit: (hash: String, dir: String)?
        try db.rows("SELECT cwd FROM files WHERE id=?", [f.fid]) { cwd = $0.text(0) }
        try db.rows("SELECT hash, dir FROM commits WHERE fid=? AND line<=? ORDER BY line DESC LIMIT 1", [f.fid, min(r.end, Int(Int32.max))]) { commit = ($0.text(0), $0.text(1)) }
        return EchoBranch.context(c.turns, n, sid8: short(f.sid), cwd: cwd, commit: commit) ?? ""
    }

    /// 把会话文件里 lo 到 hi 行的对话写成文字：我的消息、回复、阶段总结，工具调用一行概述（--tools 带输出）
    static func render(_ f: (fid: Int, path: String, title: String, sid: String, computer: String), _ lo: Int, _ hi: Int, _ label: String, _ a: Args, again: [String]) throws -> String {
        let c = try EchoExport.conversation(URL(fileURLWithPath: f.path), computer: f.computer)
        let tools = a.flags.contains("tools")
        let lim = EchoBranch.limit(for: f.sid)   // 从这里分出来的会话读原会话：分支那一轮之后的不给
        let hi = min(hi, lim ?? Int.max)
        var out = ["\(f.title) · \(f.computer) · \(short(f.sid)) · \(label)" + (lo > 0 ? "（第 \(lo) 行起）" : "")]
        var items: [[String: Any]] = []
        func inRange(_ l: Int) -> Bool { l >= lo && l <= hi }
        for t in c.turns {
            let ts = t.ts, line = t.line
            if t.role == .assistant {
                for b in t.blocks {
                    let bl = b.line
                    guard inRange(bl) else { continue }
                    switch b.kind {
                    case .text:
                        out.append("\n[\(hm(ts))] AI：" + b.text.trimmed)
                        items.append(["line": bl, "ts": ts, "role": "AI", "text": b.text])
                    case .tool:
                        let one = EchoIndex.toolLine(b.name, b.input)
                        out.append("  · 工具 " + String(one.replacingOccurrences(of: "\n", with: " ").prefix(300)))
                        var it: [String: Any] = ["line": bl, "ts": ts, "role": "工具", "text": one]
                        if tools, let r = b.result, !r.isEmpty {
                            let cut = String(r.prefix(2000))
                            out.append(cut.split(separator: "\n", omittingEmptySubsequences: false).map { "    │ " + $0 }.joined(separator: "\n") + (r.count > 2000 ? "\n    │ …（共 \(r.count) 字）" : ""))
                            it["result"] = cut
                        }
                        items.append(it)
                    case .thinking: break
                    }
                }
                continue
            }
            guard inRange(line) else { continue }
            let text = t.text.trimmed
            switch t.role {
            case .user: out.append("\n[\(hm(ts))] 我：" + text); items.append(["line": line, "ts": ts, "role": "我", "text": text])
            case .summary: out.append("\n[\(hm(ts))] 阶段总结：" + text); items.append(["line": line, "ts": ts, "role": "总结", "text": text])
            case .recap: out.append("\n[\(hm(ts))] 回顾：" + text); items.append(["line": line, "ts": ts, "role": "回顾", "text": text])
            case .command: out.append("\n[\(hm(ts))] 命令：" + text)
            case .system, .assistant: break
            }
        }
        if a.flags.contains("json") {
            return json(["session": f.sid, "title": f.title, "range": label, "items": items.map { it -> [String: Any] in
                var it = it
                it["ts"] = iso(it["ts"] as? String ?? "")
                return it
            }])
        }
        if out.count == 1 { out.append("（这一段没有对话）") }
        if lim != nil { out.append("\n（分支之后的内容不显示）") }
        return paged(out.joined(separator: "\n"), a, shell(again + (tools ? ["--tools"] : [])))
    }

    // MARK: list

    /// 一次提交：提交号前 7 位、时间、说明第一行、在哪个项目里
    struct ListCommit { var hash: String; var time: Double; var subject: String; var repo: String }

    static func list(_ a: Args) throws -> String {
        guard let data = EchoStats.loadLast(), let d = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Fail(text: "还没有总览数据：先运行 ech backup（或打开回响看一次总览）")
        }
        let (from, to) = try dayRange(a.opt["since"], a.opt["until"])
        let detail = a.flags.contains("detail")
        let db = try? openIndex()
        if detail, db == nil { throw Fail(text: "还没有索引，--detail 列不出各段：先运行 ech backup") }
        let mods = modules(db)
        let sessions = d["sessions"] as? [[String: Any]] ?? [], commits = d["commits"] as? [[String: Any]] ?? []
        var offsets: [Int: Int] = [:]
        func day(_ t: Double) -> String { EchoStats.localDay(t, &offsets) }
        // 提交归到哪个会话、各台电脑的提交记录怎么合并，都在生成总览数据时算好（EchoStats.owner、merged），和总览一致
        var byS: [String: [ListCommit]] = [:]
        for c in commits {
            guard let o = c["o"] as? String, let t = EchoStats.epoch(c["d"] as? String ?? ""), day(t) >= from, day(t) <= to else { continue }
            byS[o, default: []].append(ListCommit(hash: String((c["h"] as? String ?? "").prefix(7)), time: t, subject: c["s"] as? String ?? "", repo: c["p"] as? String ?? ""))
        }
        struct Row { var last: String; var proj: String; var title: String; var m: Int; var tok: Double; var commits: [ListCommit]; var sid: String; var app: String; var computer: String; var path: String }
        var rows: [Row] = []
        for s in sessions {
            let days = (s["days"] as? [String: [String: Any]] ?? [:]).filter { $0.key >= from && $0.key <= to }
            guard !days.isEmpty else { continue }
            if let app = a.opt["agent"], (s["a"] as? String ?? "claude") != app { continue }
            if let p = a.opt["project"], !projectMatches(s["w"] as? String ?? "", p) { continue }
            let id = s["id"] as? String ?? ""
            let cs = (byS[id] ?? []).sorted { $0.time < $1.time }
            let m = days.values.reduce(0) { $0 + ($1["m"] as? Int ?? 0) }
            if m == 0, tok(s, from, to) == 0, cs.isEmpty { continue }   // 空会话不列
            // AI 一次都没回复的 Claude 会话（测试、开了就关）不列；Claude 每次回复都记 Token，Codex 的旧会话不记，不按这条筛
            if (s["a"] as? String ?? "claude") == "claude", tok(s, "", "9") == 0, cs.isEmpty { continue }
            rows.append(Row(last: days.keys.max()!, proj: s["d"] as? String ?? "", title: s["t"] as? String ?? "", m: m, tok: tok(s, from, to),
                            commits: cs, sid: sessionID(id), app: s["a"] as? String ?? "claude", computer: s["c"] as? String ?? "", path: id))
        }
        rows.sort { $0.last != $1.last ? $0.last > $1.last : $0.tok > $1.tok }
        func vers(_ cs: [ListCommit]) -> [String] { versionNames(cs.map { (subject: $0.subject, repo: $0.repo) }, mods) }
        /// 这个会话在日期范围里的各段：没有做了什么、也没有版本的不列
        func segs(_ r: Row) throws -> [Seg] {
            guard detail, let db else { return [] }
            var fid: Int?
            try db.rows("SELECT id FROM files WHERE path=?", [r.path]) { fid = $0.int(0) }
            guard let fid else { return [] }
            return try loadSegs(db, fid: fid, mods).filter { s in
                let t0 = EchoStats.epoch(s.t0) ?? 0, t1 = EchoStats.epoch(s.t1) ?? t0
                return day(t1) >= from && day(t0) <= to && !(s.head.isEmpty && s.versions.isEmpty)
            }
        }
        if a.flags.contains("json") {
            return json(["from": from, "to": to, "sessions": try rows.map { r -> [String: Any] in
                var one: [String: Any] = ["last": r.last, "project": r.proj, "title": r.title, "messages": r.m, "tokens": Int(r.tok), "session": r.sid, "app": r.app, "computer": r.computer,
                 "versions": vers(r.commits), "commits": r.commits.map { ["hash": $0.hash, "time": iso($0.time), "subject": $0.subject, "repo": $0.repo] }]
                if detail { one["segs"] = try segs(r).map { segJSON($0, sid: r.sid) } }
                return one
            }])
        }
        let tm = rows.reduce(0) { $0 + $1.m }, tt = rows.reduce(0.0) { $0 + $1.tok }, tc = rows.reduce(0) { $0 + $1.commits.count }
        var fresh = EchoStats.lastUpdated.map { "总览数据更新于 " + bj($0, "M月d日 HH:mm") } ?? ""
        if detail, let db { fresh += (fresh.isEmpty ? "" : "，") + indexHead(db) }
        var out = ["\(from) 至 \(to)：\(rows.count) 个会话，我的消息 \(tm) 条，Token \(fmtTok(tt))，提交 \(tc) 次" + (fresh.isEmpty ? "" : "。" + fresh)]
        for r in rows {
            let v = vers(r.commits)
            var line = "\(r.last.dropFirst(5)) \(r.proj) · \(r.title) · \(r.m) 条 · \(fmtTok(r.tok))"
            if !r.commits.isEmpty {
                var order: [String] = [], n: [String: Int] = [:]
                for c in r.commits { if n[c.repo] == nil { order.append(c.repo) }; n[c.repo, default: 0] += 1 }
                order.sort { n[$0]! > n[$1]! }
                line += " · 提交 \(r.commits.count)（" + (order.count == 1 ? order[0] : order.map { "\($0) \(n[$0]!)" }.joined(separator: "、")) + "）"
                if !v.isEmpty { line += " · 版本 " + versText(v) }
            }
            line += " · \(short(r.sid))"
            out.append(line)
            for s in try segs(r) { out += segText(s, sid: r.sid, indent: "    ") }
        }
        if rows.isEmpty { out.append("这段时间没有会话") }
        else if detail { out.append("\n读某一段：ech read <会话>#<段号>；接着某个会话的最新进展：ech context <会话>") }
        return paged(out.joined(separator: "\n"), a, shell(["ech", "list"] + a.opt.filter { $0.key != "page" }.flatMap { ["--" + $0.key, $0.value] } + (detail ? ["--detail"] : [])))
    }

    // MARK: 版本的写法

    /// 版本「后台接口 0.14.2」里的模块名；只有号码的（0.8.1）是空
    static func module(_ key: String) -> String {
        guard let i = key.lastIndex(of: " ") else { return "" }
        return String(key[..<i])
    }

    /// 出现过的模块名：索引里各个会话做的提交，说明开头的版本前面那个名字，在两条以上的说明里出现过的才算（只出现一次的多是顺手写的一段话）
    static func modules(_ db: EchoDB?) -> Set<String> {
        var n: [String: Int] = [:]
        try? db?.rows("SELECT DISTINCT subject FROM commits") { for v in Set(EchoIndex.versions($0.text(0)).filter { !$0.junk }.map(\.mod)) { n[v, default: 0] += 1 } }
        return Set(n.filter { $0.value >= 2 }.keys)
    }

    /// 一组提交的版本，ech list、segments、search 都用这一套：说明开头并列的几个都算；模块名里带着别的模块名的归过去（canonical）；
    /// 号码前面写的是一段说明（「验收记录改为 2.5.4」「增加2.5.0全量」）、又归不到模块的，当只写了号码；
    /// 冒号后的名字归不到模块、冒号前是（或带着）出现过的模块的，算冒号前的（「公共层：宽网页改记 v0.14.7」「主页版本改号：搜索框光圈两条 v0.10.8」）；
    /// 只写了号码的（v0.8.1 左栏日期筛选）是这个项目的版本，前面写上项目名，免得几个项目的号码混在一起；不重复
    static func versionNames(_ cs: [(subject: String, repo: String)], _ mods: Set<String>) -> [String] {
        var out: [String] = []
        for c in cs {
            for v in EchoIndex.versions(c.subject) {
                var k = v.key
                let lost = v.mod.isEmpty || (!mods.contains(v.mod) && canonical(k, mods) == k)   // 名字归不到模块
                if lost, v.junk || !v.prefix.isEmpty {
                    let p = canonical(v.prefix + " " + v.num, mods)
                    if !v.prefix.isEmpty, mods.contains(module(p)) { k = p } else if v.junk { k = v.num }
                }
                let x = module(k).isEmpty && !c.repo.isEmpty ? c.repo + " " + k : canonical(k, mods)
                if !out.contains(x) { out.append(x) }
            }
        }
        return out
    }

    /// 模块名里带着另一个模块名的，归到那个模块：「记录文件管理 0.17.2」「下载页换成应用 0.13.1」「主页版本号改成 0.12.2」是在说文件管理、应用、主页的那一版，不是新模块。
    /// mods 是出现过的全部模块名；先看结尾，再看开头，最后看中间，同一种里取最长的
    static func canonical(_ key: String, _ mods: Set<String>) -> String {
        var m = module(key)
        guard !m.isEmpty else { return key }
        let num = key.dropFirst(m.count)
        for _ in 0..<3 {   // 归过去的那个名字里可能还带着更短的模块名（伙伴云 NAS 应用改 → 伙伴云 NAS 应用 → 应用）
            let cand = mods.filter { $0.count >= 2 && $0 != m && m.contains($0) }
            func best(_ ok: (String) -> Bool) -> String? { cand.filter(ok).max { ($0.count, $1) < ($1.count, $0) } }
            guard let hit = best({ m.hasSuffix($0) }) ?? best({ m.hasPrefix($0) }) ?? best({ _ in true }) else { break }
            m = hit
        }
        return m + num
    }

    /// 会话 ID 的短写法，用在引用里：Claude Code 的取前 8 位；Codex 的是按时间排的 UUIDv7，前 8 位约一分钟才变，取前 13 位
    static func short(_ sid: String) -> String {
        let c = Array(sid)
        return c.count >= 36 && c[14] == "7" ? String(c.prefix(13)) : String(c.prefix(8))
    }

    /// 备份文件路径 → 会话 ID（Codex 的文件名是 rollout-时间-会话ID）
    static func sessionID(_ path: String) -> String {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return name.hasPrefix("rollout-") ? String(name.suffix(36)) : name
    }

    /// 版本按模块合起来写，一个模块超过 3 个只写头尾：文件管理 0.17.2 至 0.19.0（7 个）、公共层 0.13.2、0.13.3
    static func versText(_ v: [String]) -> String {
        var order: [String] = [], nums: [String: [String]] = [:]
        for k in v {
            let m = module(k)
            if nums[m] == nil { order.append(m) }
            nums[m, default: []].append(m.isEmpty ? k : String(k.dropFirst(m.count + 1)))
        }
        return order.map { m in
            let n = nums[m]!
            return (m.isEmpty ? "" : m + " ") + (n.count <= 3 ? n.joined(separator: "、") : "\(n.first!) 至 \(n.last!)（\(n.count) 个）")
        }.joined(separator: "、")
    }

    /// 一个会话在日期范围里的 Token 合计（各模型的输入、输出、读缓存、写缓存加起来）
    static func tok(_ s: [String: Any], _ from: String, _ to: String) -> Double {
        var t = 0.0
        for (k, v) in s["days"] as? [String: [String: Any]] ?? [:] where k >= from && k <= to {
            for (_, arr) in v["k"] as? [String: [Double]] ?? [:] { t += arr.reduce(0, +) }
        }
        return t
    }

    static func fmtTok(_ t: Double) -> String { t >= 1e6 ? String(format: "%.1fM", t / 1e6) : String(format: "%.0fK", t / 1e3) }

    // MARK: backup

    static func backup(_ a: Args) throws -> String {
        let r = EchoBackupJob.run()
        var out: [String] = []
        switch r.result {
        case .success(let res):
            out.append(String(format: "备份完成：%d 个文件，写入 %d（%d 个只接了新增的行），失败 %d，%.1f 秒", res.total, res.copied, res.appended, res.failures.count, res.seconds))
            for f in res.failures.prefix(5) { out.append("  备份失败：\(f.path)：\(f.message)") }
        case .failure(let e):
            throw Fail(text: "备份失败：" + e.localizedDescription)
        }
        let root = EchoPrefs.backupRoot
        let sessions = EchoLibrary.scan(backupRoot: root)
        let ix = try EchoIndex.update(backupRoot: root, sessions: sessions)
        out.append(String(format: "索引：%d 个会话，更新 %d 个，%.1f 秒", ix.total, ix.changed, ix.seconds))
        let t0 = Date(), n = EchoGitLog.write(EchoGitLog.dirs(sessions))
        out.append(String(format: "提交记录：写了 %d 个仓库，%.1f 秒", n, Date().timeIntervalSince(t0)))
        _ = EchoStats.build(sessions, deleted: EchoDeleted.loadAll(root))
        out.append("总览数据已更新")
        return out.joined(separator: "\n")
    }

    /// 只更新索引和总览数据，不备份（索引坏了、刚升级时用）
    static func index() throws -> String {
        let root = EchoPrefs.backupRoot, sessions = EchoLibrary.scan(backupRoot: root)
        let ix = try EchoIndex.update(backupRoot: root, sessions: sessions)
        _ = EchoStats.build(sessions, deleted: EchoDeleted.loadAll(root))
        return String(format: "索引：%d 个会话，更新 %d 个，删掉 %d 个，%.1f 秒；总览数据已更新", ix.total, ix.changed, ix.removed, ix.seconds)
    }

    // MARK: mv

    /// 改文件夹名或挪位置，本机的会话（Claude Code、Codex）随之移动（和左栏目录右键「改名」同一套）。
    /// 旧路径已经不在了（在访达里改过了），或是指向新路径的软链（另一台电脑经 iCloud 同步来的），只挪会话；--dry-run 只说会做什么
    static func mv(_ a: Args) throws -> String {
        guard a.pos.count == 2 else { throw Fail(text: "用法：ech mv <旧路径> <新路径> [--dry-run]") }
        let cwd = FileManager.default.currentDirectoryPath
        func abs(_ s: String) -> String {
            let e = (s as NSString).expandingTildeInPath
            return ((e.hasPrefix("/") ? e : (cwd as NSString).appendingPathComponent(e)) as NSString).standardizingPath
        }
        let from = abs(a.pos[0])
        let t = mvTarget(from: from, to: abs(a.pos[1]))
        let to = t.to, fromExists = t.moveFolder
        if t.gone { throw Fail(text: "\(from) 和 \(to) 都不存在") }
        let root = EchoPrefs.backupRoot
        let p = EchoDirMove.plan(from: from, to: to, sessions: EchoLibrary.scan(backupRoot: root), moveFolder: fromExists)
        if let r = p.refuse { throw Fail(text: r) }
        // 写解析软链之后的真实路径，实际挪的就是它们
        let what = fromExists ? "把 \(p.from) 改成 \(p.to)" : t.link ? "\(from) 是指向 \(p.to) 的软链，只把会话移到 \(p.to)" : "\(from) 已不存在，只把会话移到 \(p.to)"
        if a.flags.contains("json") && a.flags.contains("dry-run") {
            return json(["from": from, "to": to, "moveFolder": fromExists, "sessions": p.count, "skipped": p.skipped.count, "missing": p.missing.count, "busy": p.busy?.meta.title ?? "",
                         "memories": p.memories.map { ["from": $0.from.path, "to": $0.to.path, "whole": $0.whole, "conflicts": $0.conflicts] }, "memoryUnsure": p.memoryUnsure])
        }
        if a.flags.contains("dry-run") {
            var out = "预览：\(what)；\(EchoDirMove.describe(p))。"
            if let b = p.busy { out += "\n「\(b.meta.title)」正在使用，现在执行" + (fromExists ? "会整个不动。" : "会跳过它，记忆也不移动。") }
            for m in p.memories where !m.conflicts.isEmpty {
                out += "\n记忆 \(m.to.path) 已有同名文件，这些不覆盖：" + m.conflicts.joined(separator: "、")
            }
            if !p.memoryUnsure.isEmpty { out += "\n对应不上唯一文件夹、不移动的记忆：" + p.memoryUnsure.map { "~/.claude/projects/\($0)/memory" }.joined(separator: "、") }
            return out + "\n去掉 --dry-run 执行。"
        }
        let r = try EchoDirMove.run(p)
        _ = try? EchoIndex.update(backupRoot: root)
        var out = (fromExists ? "已把 \(p.from) 改成 \(p.to)" : "已把会话移到 \(p.to)") + "；移动了 \(r.done) 个会话。"
        if p.count > r.done, let e = r.error { out += "\n其余未移动：" + e.localizedDescription }
        if r.memory.moved > 0 { out += "\n移动了 \(r.memory.moved) 份 Claude 记忆。" }
        if !r.memory.conflicts.isEmpty { out += "\n这些记忆文件在新位置有同名的，没有移动，请自己处理：\n" + r.memory.conflicts.map { "  " + $0 }.joined(separator: "\n") }
        if let e = r.memory.error { out += "\n记忆没有全部移动：" + e.localizedDescription }
        if p.busy != nil, !p.memories.isEmpty { out += "\n有会话正在使用，记忆没有移动，结束后再运行一次。" }
        let rest = EchoDirMove.describe(Plan(skipped: p.skipped, missing: p.missing))
        if !p.skipped.isEmpty || !p.missing.isEmpty { out += "\n" + rest + "。" }
        return out
    }

    /// ech mv 实际做什么：新路径是已有的文件夹时挪进去（和 mv 一样）；旧路径已不存在、或是指向新路径的软链时只挪会话（moveFolder 为 false），
    /// 软链留在原处。比对时两边都解析软链，新路径写软链路径或真实路径都认。gone：两边都不存在
    static func mvTarget(from: String, to: String) -> (to: String, moveFolder: Bool, link: Bool, gone: Bool) {
        let fm = FileManager.default
        if (try? fm.destinationOfSymbolicLink(atPath: from)) != nil, EchoPath.real(from) == EchoPath.real(to) { return (to, false, true, false) }
        var isDir: ObjCBool = false
        let fromExists = fm.fileExists(atPath: from, isDirectory: &isDir) && isDir.boolValue
        if fromExists, fm.fileExists(atPath: to, isDirectory: &isDir), isDir.boolValue { return ((to as NSString).appendingPathComponent((from as NSString).lastPathComponent), true, false, false) }
        return (to, fromExists, false, !fromExists && !fm.fileExists(atPath: to))
    }

    private static func Plan(skipped: [EchoSession], missing: [EchoSession]) -> EchoDirMove.Plan {
        var x = EchoDirMove.Plan(from: "", to: "", moveFolder: false)
        x.skipped = skipped; x.missing = missing
        return x
    }

    // MARK: schema、skill

    /// 各命令的用法只写在这一处：ech help、ech schema 都从它出，哪些参数不带值（flag）也从它取。arg 是用法说明里参数值的写法
    static let commands: [[String: Any]] = {
        let page: [String: Any] = ["name": "--page", "arg": "页码"], json: [String: Any] = ["name": "--json", "flag": true]
        let day = "2026-11-16 | 2026/11/16 | 11-16 | 7d"
        let appValues = EchoProviders.all.map(\.source.rawValue).joined(separator: "|")
        let project: [String: Any] = ["name": "--project", "arg": "词", "desc": "会话文件夹的路径或项目（code/NAS）里有这个词，search 和 list 同一个比法"]
        return [
            ["command": "search", "summary": "按关键词找会话和段（只读）。默认只找对话：我说的、回顾、阶段总结、AI 回的",
             "args": [["name": "关键词", "required": true, "desc": "空格分开的几个词都要有；3 个字以上走全文索引"]],
             "options": [["name": "--agent", "arg": appValues], ["name": "--since", "arg": "日期", "values": day], ["name": "--until", "arg": "日期", "values": day], project,
                         ["name": "--session", "arg": "会话", "desc": "只在这个会话里搜"],
                         ["name": "--limit", "arg": "20", "default": 20], ["name": "--tools", "flag": true, "desc": "连工具调用和命令一起找"], page, json]],
            ["command": "list", "summary": "按时间列会话、我的消息、Token、提交和版本（只读，取总览数据，和总览一致；默认最近 7 天）。提交是各台电脑备份时记下的，本机没拉取的仓库也有；JSON 里每次提交带项目 repo",
             "options": [["name": "--since", "arg": "日期", "default": "7d", "values": day], ["name": "--until", "arg": "日期", "default": "今天", "values": day], project, ["name": "--agent", "arg": appValues],
                         ["name": "--detail", "flag": true, "desc": "每个会话带上日期范围里的各段，写法和 ech segments 一样"], page, json]],
            ["command": "segments", "summary": "列一个会话的全部分段：引用（如 ce57ce36#3）、起止行、时间、版本、这一段做了什么（回顾，没有时取第一句话；只读）。要一段时间里多个会话的分段用 ech list --detail",
             "args": [["name": "会话", "required": true, "desc": "会话 ID 前 8 位或备份文件路径"]], "options": [page, json]],
            ["command": "read", "summary": "把一段读成对话文字（只读）：ce57ce36#3 第 3 段，ce57ce36#L1200-1500 这几行；只写会话读最后一段，要接着这个会话做用 ech context",
             "args": [["name": "引用", "required": true, "desc": "会话#段号、会话#L起-止，或只写会话"]],
             "options": [["name": "--tools", "flag": true, "desc": "带上工具输出，每条前 2000 字"], page, json]],
            ["command": "context", "summary": "续上一个会话：最近一次压缩的阶段总结和之后的全部对话，新会话开头读它就能接着做（只读）。带轮次时从那一轮分支：只读到那一轮为止，写成压缩后摘要的样子，调它的会话之后再查原会话，那一轮之后的不出现",
             "args": [["name": "会话", "required": true], ["name": "轮次", "desc": "第几轮（我的第几条消息，和对话页「N 次提问」同一个数法）"]], "options": [["name": "--tools", "flag": true], page, json]],
            ["command": "resume", "summary": "会话的恢复命令（Claude 用 claude --resume，Codex 用 codex resume，Antigravity 用 agy -r），贴到终端或其他能运行命令的应用里接着聊原会话；挪过文件夹的用新文件夹（只读）",
             "args": [["name": "会话", "required": true]], "options": [json]],
            ["command": "mv", "summary": "改名或移动文件夹，本机的会话和 Claude 记忆随之移动（会写：访达里的文件夹、~/.claude 的会话和记忆位置、~/.codex/state_5.sqlite 的会话文件夹、备份）；旧路径已不存在时，或是指向新路径的软链时，只移动会话",
             "args": [["name": "旧路径", "required": true], ["name": "新路径", "required": true, "desc": "是已有的文件夹时移入其中，和 mv 一样"]],
             "options": [["name": "--dry-run", "flag": true, "desc": "只说会做什么，不动文件"], json]],
            ["command": "backup", "summary": "备份、写本机仓库的提交记录、更新索引和总览数据（和回响的「立即备份」一样，会写备份目录；仓库只读）"],
            ["command": "index", "summary": "只更新索引和总览数据，不备份"],
            ["command": "schema", "summary": "各命令的参数（JSON）", "args": [["name": "命令", "required": false]]],
            ["command": "install-skill", "summary": "装 ech skill 到 ~/.claude/skills/ech，本机有 Codex、Antigravity 时同步安装到各自技能目录（同名的先删再装）"],
        ]
    }()

    static func schema(_ a: Args) throws -> String {
        if let c = a.pos.first {
            guard let one = commands.first(where: { $0["command"] as? String == c }) else { throw Fail(text: "没有「\(c)」这个命令") }
            return json(one)
        }
        return json(["version": appVersion ?? "", "commands": commands])
    }

    static var skillDir: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/skills/ech") }
    /// Codex 的 skill 目录：本机装了 Codex（有 ~/.codex）时也装一份，哪家 AI 都能用
    static var codexSkillDir: URL? {
        let codex = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex")
        return FileManager.default.fileExists(atPath: codex.path) ? codex.appendingPathComponent("skills/ech") : nil
    }

    /// 应用里带的 skill：Contents/Resources/skills/ech
    static var bundledSkill: URL? {
        let u = (appBundle ?? Bundle.main.bundleURL).appendingPathComponent("Contents/Resources/skills/ech")
        return FileManager.default.fileExists(atPath: u.appendingPathComponent("SKILL.md").path) ? u : nil
    }

    static func skillVersion(_ dir: URL) -> String? {
        guard let s = try? String(contentsOf: dir.appendingPathComponent("SKILL.md"), encoding: .utf8) else { return nil }
        for line in s.split(separator: "\n").prefix(20) where line.hasPrefix("version:") {
            return line.dropFirst(8).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        }
        return nil
    }

    static var allSkillDirs: [URL] { EchoProviders.all.compactMap(\.skillDir) }

    static func installSkill() throws -> String {
        guard let src = bundledSkill else { throw Fail(text: "应用里没有带 skill，请从装好的回响里运行 ech") }
        let fm = FileManager.default
        let dirs = allSkillDirs
        for d in dirs {
            try fm.createDirectory(at: d.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: d.path) { try fm.removeItem(at: d) }
            try fm.copyItem(at: src, to: d)
        }
        return "已安装 ech skill \(skillVersion(skillDir) ?? "")：" + dirs.map { ($0.path as NSString).abbreviatingWithTildeInPath }.joined(separator: "、")
    }

    /// 装的 skill 比应用旧时提醒一句（照 hac 的版本提示）
    static func skillNotice() -> String? {
        guard let app = appVersion, let bundled = bundledSkill.flatMap(skillVersion) else { return nil }
        let installed = skillVersion(skillDir)
        guard installed != bundled else { return nil }
        return installed == nil ? "（还没装 ech skill：运行 ech install-skill）" : "（ech skill 是 \(installed!)，回响是 \(app)：运行 ech install-skill 更新）"
    }
}

/// 装命令行工具：~/.local/bin/ech 指向应用里的程序，再装 skill。首次设置完成时装一次，设置「通用」里能手动装；
/// 装过的每次启动时检查一遍（应用挪了位置、升级了），替身和 skill 跟上
enum EchoCLIInstall {
    static var link: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/bin/ech") }
    static var target: String? { Bundle.main.executablePath }

    /// 已经装过：~/.local/bin/ech 是个替身（指向哪都算，启动时会修正）
    static var installed: Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil }

    /// ~/.local/bin 在不在终端的 PATH 里（Claude Code 的终端也是从登录 shell 继承的）。
    /// 从访达打开的回响自己的 PATH 很短，不准：问一次登录 shell（读 .zprofile、.zshrc），3 秒没回就按不在算
    static let inPath: Bool = {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
        p.arguments = ["-ilc", "echo \"$PATH\""]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let deadline = Date().addingTimeInterval(3)
        while p.isRunning, Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); return false }
        let path = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let dir = link.deletingLastPathComponent().path
        return path.split(whereSeparator: { $0 == ":" || $0 == "\n" }).contains { $0 == dir || $0 == "$HOME/.local/bin" }
    }()

    static func install() throws {
        guard let target else { throw EchoCLI.Fail(text: "找不到回响的程序") }
        let fm = FileManager.default
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        if installed || fm.fileExists(atPath: link.path) {
            guard installed else { throw EchoCLI.Fail(text: "\(link.path) 已有别的文件，没有覆盖") }
            try fm.removeItem(at: link)
        }
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: target)
        _ = try EchoCLI.installSkill()
    }

    /// 启动时：装过的，替身不指向当前程序就重建，skill 和应用版本不一致就重装
    static func refreshIfInstalled() {
        guard installed, let target else { return }
        let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)
        let want = EchoCLI.bundledSkill.flatMap(EchoCLI.skillVersion)
        let staleSkill = EchoCLI.allSkillDirs.contains { want != EchoCLI.skillVersion($0) }
        if dest != target || staleSkill {
            do { try install() } catch { NSLog("回响：更新命令行工具失败：%@", error.localizedDescription) }
        }
    }
}
