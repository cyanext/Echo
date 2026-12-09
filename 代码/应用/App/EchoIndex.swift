// ech 用的本机索引（需求 需求文档/版本需求/v0.9.0-ech命令和skill.html、v0.17.0-ech周报摘要.html）：每个会话按压缩点、版本提交、北京时间跨天分段，
// 我的消息、回复文字、阶段总结、工具调用的命令进全文索引（SQLite FTS5，trigram 分词，中文按字串匹配）；会话里做的提交单独一张表。
// 索引放本机 ~/Library/Application Support/回响/索引.sqlite，不放 iCloud；只读备份，回响或 ech backup 备份完增量更新。
import Foundation
import SQLite3

/// 很薄的一层 SQLite：开库、执行、预编译语句
final class EchoDB {
    let db: OpaquePointer
    /// create 为 false 时文件不在就报错，不新建（改别的应用的库时用）
    init(_ url: URL, readonly: Bool = false, create: Bool = true) throws {
        var p: OpaquePointer?
        let flags = readonly ? SQLITE_OPEN_READONLY : (create ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READWRITE)
        guard sqlite3_open_v2(url.path, &p, flags | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let p else {
            throw EchoDB.fail(p.map { String(cString: sqlite3_errmsg($0)) } ?? "打不开索引")
        }
        db = p
        sqlite3_busy_timeout(db, 5000)
    }
    deinit { sqlite3_close_v2(db) }

    static func fail(_ s: String) -> Error { CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: s]) }

    func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let m = err.map { String(cString: $0) } ?? "SQL 出错"
            sqlite3_free(err)
            throw EchoDB.fail(m)
        }
    }

    func prepare(_ sql: String) throws -> EchoStmt {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw EchoDB.fail(String(cString: sqlite3_errmsg(db))) }
        return EchoStmt(s)
    }

    /// 查询：每行回调一次
    func rows(_ sql: String, _ args: [Any?] = [], _ body: (EchoStmt) throws -> Void) throws {
        let st = try prepare(sql)
        try st.bind(args)
        while try st.step() { try body(st) }
    }

    var lastID: Int64 { sqlite3_last_insert_rowid(db) }
    var changes: Int { Int(sqlite3_changes(db)) }   // 上一条 UPDATE、DELETE 改了几行
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class EchoStmt {
    let s: OpaquePointer
    init(_ s: OpaquePointer) { self.s = s }
    deinit { sqlite3_finalize(s) }

    func bind(_ args: [Any?]) throws {
        sqlite3_reset(s)
        sqlite3_clear_bindings(s)
        for (i, a) in args.enumerated() {
            let k = Int32(i + 1)
            switch a {
            case nil: sqlite3_bind_null(s, k)
            case let v as Int: sqlite3_bind_int64(s, k, Int64(v))
            case let v as Int64: sqlite3_bind_int64(s, k, v)
            case let v as Double: sqlite3_bind_double(s, k, v)
            case let v as String: sqlite3_bind_text(s, k, v, -1, SQLITE_TRANSIENT)
            default: sqlite3_bind_text(s, k, "\(a!)", -1, SQLITE_TRANSIENT)
            }
        }
    }

    @discardableResult
    func step() throws -> Bool {
        let r = sqlite3_step(s)
        if r == SQLITE_ROW { return true }
        if r == SQLITE_DONE { return false }
        throw EchoDB.fail(String(cString: sqlite3_errmsg(sqlite3_db_handle(s))))
    }

    func run(_ args: [Any?]) throws { try bind(args); try step() }
    func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }
    func double(_ i: Int32) -> Double { sqlite3_column_double(s, i) }
    func text(_ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
}

enum EchoIndex {
    static var url: URL { EchoLibrary.supportDir.appendingPathComponent("索引.sqlite") }
    /// 表结构改了就加一，旧索引整个重建
    static let schemaVersion = "9"   // 4：回顾（recap）进索引，分段第一句优先用回顾；5：会话里做的提交单独一张表（各段的版本从它算，segs 不再存），分段第一句太短时改用这段最后一句回复；
                                     // 6：files 记行数和开头、末尾的校验（lines、sig），备份文件只在末尾变长时只换新增的行；
                                     // 7：全文索引只收对话（工具调用占了四分之三的字，--tools 时逐行比对），空出来的页随时还给磁盘；
                                     // 8：会话列表、总览、存储页按文件读出的结果也存进来（cache 表），不再各写一个 JSON 文件；
                                     // 9：认提交时先去掉 heredoc 的内容（脚本里写到的 git commit 不算），-F - 的说明从 heredoc 取
    /// 一行进索引的字最多多长：贴进来的长文按前面这些字搜
    static let maxText = 8000

    struct Row { var line: Int; var role: String; var ts: String; var text: String }
    /// vers 只用来定在哪里分段（一个版本最后一次提交结束这一段），不进索引：显示的版本从 commits 表算（EchoCLI.segVersions）
    struct Seg { var n: Int; var l0: Int; var l1: Int; var t0: String; var t1: String; var vers: [String]; var head: String; var kind: String
        var recap = ""   // 这一段最后一条回顾：段的第一句优先用它（Claude 写的阶段小结，比我说的第一句更能说明这段做了什么）
        var reply = ""   // 这一段最后一句回复：没有回顾、我说的第一句又不到 6 个字（「可以」「继续」「先做这个吧」）时用它；Claude 的空话「No response requested.」不算
    }
    /// 会话里做的一次提交：在哪一行、什么时候、提交号（输出里没有时为空）、说明第一行、在哪个文件夹里提交的
    struct CommitRow: Equatable { var line: Int; var ts: String; var hash: String; var subject: String; var dir: String }

    // MARK: 从整理好的会话取行

    /// 整理好的会话（EchoExport.conversation）里要进索引的行：我的消息、阶段总结、斜杠命令、回复文字、工具调用一行概述。
    /// 系统注入的消息、思考过程、工具输出不进
    static func rows(_ turns: [EchoTurn]) -> [Row] {
        var out: [Row] = []
        func add(_ line: Int, _ role: String, _ ts: String, _ text: String) {
            let t = text.trimmed
            guard !t.isEmpty else { return }
            out.append(Row(line: line, role: role, ts: ts, text: String(t.prefix(maxText))))
        }
        for t in turns {
            switch t.role {
            case .user: add(t.line, "我", t.ts, t.text)
            case .summary: add(t.line, "总结", t.ts, t.text)
            case .recap: add(t.line, "回顾", t.ts, t.text)
            case .command: add(t.line, "命令", t.ts, t.text)
            case .assistant:
                for b in t.blocks {
                    switch b.kind {
                    case .text: add(b.line, "AI", t.ts, b.text)
                    case .tool: add(b.line, "工具", t.ts, toolLine(b.name, b.input))
                    case .thinking: break
                    }
                }
            case .system: break
            }
        }
        return out.sorted { $0.line < $1.line }
    }

    /// 工具调用写成一行：工具名加最能说明在干什么的那个参数（命令、说明、文件、搜索词）
    static func toolLine(_ name: String, _ input: Any?) -> String {
        let cmd = command(input)
        if !cmd.isEmpty { return name + " " + cmd }
        let d = input as? [String: Any] ?? [:]
        for k in ["description", "file_path", "path", "pattern", "query", "url", "prompt", "skill"] {
            if let v = d[k] as? String, !v.isEmpty { return name + " " + String(v.prefix(400)) }
        }
        return name
    }

    /// 工具调用里的终端命令：Claude 的 Bash 是 command，Codex 的是 cmd 或 command（字符串或数组），Antigravity 的 run_command 是 CommandLine
    static func command(_ input: Any?) -> String {
        let d = input as? [String: Any] ?? [:]
        for k in ["command", "cmd", "CommandLine"] {
            if let s = d[k] as? String { return s }
            if let a = d[k] as? [String] { return a.joined(separator: " ") }
        }
        return ""
    }

    /// 版本号：只认说明开头的「模块 v1.2.3」「v1.2.3」，说明中间顺带提到的版本号不算。分段、要点栏（webJSON 的 ver）、ech 都用这一套
    private static let headVer = try! NSRegularExpression(pattern: #"^\s*(?:(?!v?\d)([^\s:：]{1,6})[:：]\s*)?([\p{L}\p{N}_ -]{0,12}?)\s*(?:(v?)(\d+\.\d+\.\d+)|v(\d+\.\d+))(?![\d.])"#, options: [.caseInsensitive])
    /// 号码前面说的是动作：名字结尾是这些词的去掉（「主页版本号改成」留「主页版本号」，「补」去完是空的）
    private static let verbs = ["改记", "改指", "改为", "改成", "改叫", "改号", "换成", "挪到", "升为", "升到", "增加", "新增", "记录", "补记", "撤回", "更新", "发布", "上线", "补", "改",
                                "record", "update", "release", "bump", "add"]

    /// 说明开头的一个版本。prefix：「公共层：…」冒号前的名字；mod：号码前面的名字，认不出是模块时空着；
    /// bare：号码前面本来就没写名字；junk：号码前面写的是一段说明（去掉了动作，或号码和字连着），剩下的名字要归得到模块才算（EchoCLI.versionNames）；
    /// said：号码前面原来写了几个字；end：在说明里到哪结束（UTF-16）
    struct Ver: Equatable {
        var prefix: String, mod: String, num: String, bare: Bool, junk: Bool, said: Int, end: Int
        var key: String { (mod + " " + num).trimmed }
    }

    static func headVersion(_ label: String) -> Ver? {
        let ns = label as NSString
        guard let m = headVer.firstMatch(in: label, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func g(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
        let said = (g(2) ?? "").trimmed
        var mod = said
        while let last = mod.last, " _-".contains(last) { mod.removeLast() }
        if mod.lowercased().hasSuffix("v") { mod.removeLast() }
        mod = mod.trimmed
        let bare = mod.isEmpty
        var junk = false
        // 没写 v 的号码和前后的字连着（「增加2.5.0全量」「记录2.5.0第一块」）：是说明里提到的号码，前面的字不当模块名
        if g(3) == "" {
            let at = m.range(at: 4)
            func letter(_ i: Int) -> Bool {
                guard i >= 0, i < ns.length, let u = UnicodeScalar(ns.character(at: i)) else { return false }
                return CharacterSet.letters.contains(u)
            }
            if !bare, letter(at.location - 1) || letter(at.upperBound) { mod = ""; junk = true }
        }
        var cut = true
        while cut {
            cut = false
            if let v = verbs.first(where: { mod.lowercased().hasSuffix($0) }) { mod = String(mod.dropLast(v.count)).trimmed; cut = true; junk = true }
        }
        return Ver(prefix: g(1) ?? "", mod: mod, num: g(4) ?? g(5) ?? "", bare: bare, junk: junk, said: said.count, end: m.range.upperBound)
    }

    static func versionKey(_ label: String) -> String? { versions(label).first?.key }
    static func versionKeys(_ label: String) -> [String] { versions(label).map(\.key) }

    /// 说明开头并列写的几个版本都取出来：「公共层 v0.13.5、文件管理 v0.17.6：图标一张表」是两个。分段只按第一个（versionKey），按时间列会话时用全部。
    /// 只写号码的并列项沿用前一个的名字（「伙伴画布 v0.3.1、v0.4.0」）；逗号后面号码前写了 6 个字以上是在接着说话（「，和伙伴画布那次的 v0.14.6 重号」），不算
    static func versions(_ label: String) -> [Ver] {
        if label.hasPrefix("Merge") || label.hasPrefix("合并") { return [] }
        guard var cur = headVersion(label) else { return [] }
        var out = [cur]
        var rest = (label as NSString).substring(from: cur.end)
        while let sep = rest.first, "、,，".contains(sep) {
            let next = String(rest.dropFirst())
            guard var v = headVersion(next), v.prefix.isEmpty, !("，,".contains(sep) && v.said > 6) else { break }
            if v.bare { (v.mod, v.prefix, v.bare, v.junk) = (cur.mod, cur.prefix, cur.bare, cur.junk) }
            if !out.contains(where: { $0.key == v.key }) { out.append(v) }
            rest = (next as NSString).substring(from: v.end)
            cur = v
        }
        return out
    }

    /// 一行工具调用里提交的版本
    static func versions(_ r: Row) -> [String] {
        guard r.role == "工具", let sp = r.text.firstIndex(of: " ") else { return [] }   // 工具调用那一行是「工具名 命令」
        return EchoStats.commitTexts(in: String(r.text[r.text.index(after: sp)...])).compactMap(versionKey)
    }

    /// 北京时间的日期（2026-11-22），分段按它跨天
    static func bjDay(_ ts: String) -> String {
        guard let t = EchoTime.fastEpoch(ts) else { return "" }
        let days = Int((t + 8 * 3600) / 86400)
        let d = Date(timeIntervalSince1970: Double(days) * 86400)
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        let x = c.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", x.year ?? 0, x.month ?? 0, x.day ?? 0)
    }

    /// 分段：阶段总结开始新的一段（压缩点）；一个版本最后一次提交结束这一段，下一行开始新的一段（和要点栏一样，提交是这一版的终点）；
    /// 北京时间跨天后我的第一句话开始新的一段。每段记起止行、起止时间、这一段里提交的版本、第一句话：
    /// 有回顾时取最后一条回顾，没有时取我说的第一句（Codex 的阶段总结也算），这一句不到 6 个字时取这一段最后一句回复
    static func segments(_ turns: [EchoTurn]) -> [Seg] {
        let rs = rows(turns)
        // 每个版本最后一次提交在哪一行
        var lastOf: [String: Int] = [:]
        for r in rs { for v in versions(r) { lastOf[v] = r.line } }
        let ends = Set(lastOf.values)
        var segs: [Seg] = []
        var cur: Seg?
        var closeNext = false
        func close(_ c: Seg) -> Seg {
            var c = c
            if !c.recap.isEmpty { c.head = firstSentence(c.recap, limit: 120) }
            else if c.head.count < 6, !c.reply.isEmpty { c.head = firstSentence(c.reply, limit: 120) }
            return c
        }
        func start(_ r: Row, _ kind: String) {
            if let c = cur { segs.append(close(c)) }
            cur = Seg(n: segs.count + 1, l0: r.line, l1: r.line, t0: r.ts, t1: r.ts, vers: [], head: "", kind: kind)
        }
        for r in rs {
            if cur == nil { start(r, "开头") }
            else if r.role == "总结" { start(r, "压缩") }
            else if closeNext { start(r, "版本后") }
            else if r.role == "我", !r.ts.isEmpty, !cur!.t1.isEmpty, bjDay(r.ts) != bjDay(cur!.t1) { start(r, "跨天") }
            closeNext = false
            cur!.l1 = r.line
            if !r.ts.isEmpty { cur!.t1 = r.ts; if cur!.t0.isEmpty { cur!.t0 = r.ts } }
            // 第一句：我说的第一句；Codex 的阶段总结是正文，可以用；Claude Code 的压缩摘要开头是固定的一句套话，跳过
            if cur!.head.isEmpty, r.role == "我" || (r.role == "总结" && !r.text.hasPrefix("This session is being continued")) { cur!.head = firstSentence(r.text) }
            if r.role == "回顾" { cur!.recap = r.text }
            if r.role == "AI", !r.text.hasPrefix("No response requested") { cur!.reply = r.text }
            for v in versions(r) where !cur!.vers.contains(v) { cur!.vers.append(v) }
            if ends.contains(r.line) { closeNext = true }
        }
        if let c = cur { segs.append(close(c)) }
        return segs
    }

    /// 第一行的第一句，最多 limit 个字。回顾和回复是 AI 写的整句，放宽到 120 字，免得英文写的半句就断
    static func firstSentence(_ s: String, limit: Int = 60) -> String {
        let line = s.split(separator: "\n").first.map(String.init) ?? s
        var out = ""
        for ch in line {
            out.append(ch)
            if "。！？!?".contains(ch) || out.count >= limit { break }
        }
        return out.trimmed
    }

    // MARK: 会话里做的提交

    /// git commit 的输出「[分支 提交号] 说明」，一行一个
    private static let commitLine = try! NSRegularExpression(pattern: #"^\[[^\]\n]{1,120} ([0-9a-f]{7,40})\] (.*)$"#, options: [.anchorsMatchLines])
    /// git log --oneline 的一行「提交号 说明」：提交时不出输出（-q）、接着打一行 git log 的，提交号从这里取
    private static let logLine = try! NSRegularExpression(pattern: #"^([0-9a-f]{7,40}) (.+)$"#, options: [.anchorsMatchLines])
    /// 命令里换文件夹的地方：cd <路径>（前面带「(」的只管这个括号里）、git -C <路径>
    private static let dirChange = try! NSRegularExpression(pattern: #"(?:^|&&|;|\n|\|)\s*(\(\s*)?cd\s+(\"[^\"\n]+\"|'[^'\n]+'|[^\s;&|()]+)|\bgit\s+-C\s+(\"[^\"\n]+\"|'[^'\n]+'|[^\s;&|()]+)"#)

    /// 会话里做的提交，从工具调用里取，不看本机的仓库：另一台电脑上提交的、本机没有这个仓库的也有。
    /// 输出里有「[分支 提交号] 说明」时按输出记（一条命令提交几次的都有）；提交时不出输出（-q）、输出被清理了的按命令里的说明记，
    /// 输出里有 git log 打出的同一条说明时带上提交号；输出写明没提交成（没有改动、出错）的不记。
    /// 文件夹：cd 到哪就是哪，后面的命令接着算；括号里的 cd 只管这条命令里它后面的提交；git -C 只管紧跟的那一次；都没有时是会话的文件夹
    static func commits(_ turns: [EchoTurn], cwd: String) -> [CommitRow] {
        var out: [CommitRow] = [], dir = cwd
        for t in turns where t.role == .assistant {
            let ts = t.ts
            for b in t.blocks where b.kind == .tool {
                let cmd = command(b.input)
                guard !cmd.isEmpty else { continue }
                let ns = cmd as NSString
                let made = EchoStats.commitMatches(in: cmd)
                // 换文件夹和提交按在命令里的先后过一遍
                var events: [(at: Int, kind: Int, text: String)] = made.map { ($0.at, 3, $0.text) }   // 0 cd，1 括号里的 cd，2 git -C，3 提交
                for m in dirChange.matches(in: cmd, range: NSRange(location: 0, length: ns.length)) {
                    let isCd = m.range(at: 2).location != NSNotFound
                    let raw = ns.substring(with: m.range(at: isCd ? 2 : 3)).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    guard !raw.contains("$"), !raw.contains("`") else { continue }   // 带变量的路径算不出来
                    events.append((m.range.location, isCd ? (m.range(at: 1).location != NSNotFound ? 1 : 0) : 2, raw))
                }
                events.sort { ($0.at, $0.kind) < ($1.at, $1.kind) }
                var sub: String?, once: String?, dirs: [String] = []
                func path(_ p: String, from base: String) -> String {
                    var p = p
                    if p.hasPrefix("~") { p = home(of: cwd) + p.dropFirst() }
                    if !p.hasPrefix("/") { p = (base as NSString).appendingPathComponent(p) }
                    return (p as NSString).standardizingPath
                }
                for e in events {
                    switch e.kind {
                    case 0: dir = path(e.text, from: dir); sub = nil
                    case 1: sub = path(e.text, from: dir)
                    case 2: once = path(e.text, from: sub ?? dir)
                    default: dirs.append(once ?? sub ?? dir); once = nil
                    }
                }
                guard !made.isEmpty else { continue }
                let line = b.line
                let result = b.result ?? ""
                let rs = result as NSString, all = NSRange(location: 0, length: rs.length)
                let hits = commitLine.matches(in: result, range: all)
                if !hits.isEmpty {
                    for (i, h) in hits.enumerated() {
                        out.append(CommitRow(line: line, ts: ts, hash: String(rs.substring(with: h.range(at: 1)).prefix(7)), subject: rs.substring(with: h.range(at: 2)).trimmed, dir: dirs[min(i, dirs.count - 1)]))
                    }
                } else if !b.isError, !["nothing to commit", "nothing added to commit", "no changes added to commit", "fatal:", "error:"].contains(where: result.contains) {
                    var logged: [String: String] = [:]   // 说明 → git log 打出的提交号
                    for m in logLine.matches(in: result, range: all) { logged[EchoStats.commitKey(rs.substring(with: m.range(at: 2)))] = String(rs.substring(with: m.range(at: 1)).prefix(7)) }
                    for (i, x) in made.enumerated() {
                        let subject = (x.text.split(separator: "\n").first.map(String.init) ?? "").trimmed
                        if !subject.isEmpty { out.append(CommitRow(line: line, ts: ts, hash: logged[EchoStats.commitKey(subject)] ?? "", subject: subject, dir: dirs[i])) }
                    }
                }
            }
        }
        return out
    }

    /// 归会话用的键：提交号前 7 位，和「m:」加说明第一行前 30 字（EchoStats.owner 按它对本机仓库里的提交）
    static func commitKeys(_ rows: [CommitRow]) -> [String] {
        var out = Set<String>()
        for r in rows {
            if !r.hash.isEmpty { out.insert(r.hash) }
            let k = EchoStats.commitKey(r.subject)
            if !k.isEmpty { out.insert("m:" + k) }
        }
        return out.sorted()
    }

    /// 索引里各个会话做的提交：备份文件路径 → 提交，按行号排。索引还没建、读不了时是空的
    static func sessionCommits() -> [String: [CommitRow]] {
        guard FileManager.default.fileExists(atPath: url.path), let db = try? open(readonly: true) else { return [:] }
        var out: [String: [CommitRow]] = [:]
        try? db.rows("SELECT f.path, c.line, c.ts, c.hash, c.subject, c.dir FROM commits c JOIN files f ON f.id = c.fid ORDER BY c.fid, c.line") {
            out[$0.text(0), default: []].append(CommitRow(line: $0.int(1), ts: $0.text(2), hash: $0.text(3), subject: $0.text(4), dir: $0.text(5)))
        }
        return out
    }

    /// 路径所在的家目录（/Users/名字），会话是另一台电脑上的时候和本机的不一样
    static func home(of path: String) -> String {
        let c = path.split(separator: "/")
        return c.count >= 2 && c[0] == "Users" ? "/Users/" + c[1] : NSHomeDirectory()
    }

    // MARK: 建、更新

    static func open(readonly: Bool = false) throws -> EchoDB {
        let db = try EchoDB(url, readonly: readonly)
        if readonly { return db }
        try db.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
        try db.exec("CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT)")
        var ver = ""
        try db.rows("SELECT v FROM meta WHERE k='schema'") { ver = $0.text(0) }
        if ver != schemaVersion {
            try db.exec("""
            DROP TABLE IF EXISTS files; DROP TABLE IF EXISTS segs; DROP TABLE IF EXISTS cache; DROP TABLE IF EXISTS lines; DROP TABLE IF EXISTS fts; DROP TABLE IF EXISTS commits;
            DROP TRIGGER IF EXISTS lines_ai; DROP TRIGGER IF EXISTS lines_ad;
            CREATE TABLE files(id INTEGER PRIMARY KEY, path TEXT UNIQUE, size INTEGER, mtime REAL, sid TEXT, app TEXT, computer TEXT,
                               title TEXT, cwd TEXT, start TEXT, end TEXT, lines INTEGER, sig TEXT);
            CREATE TABLE segs(fid INTEGER, n INTEGER, l0 INTEGER, l1 INTEGER, t0 TEXT, t1 TEXT, head TEXT, kind TEXT);
            CREATE INDEX segs_fid ON segs(fid, n);
            CREATE TABLE commits(fid INTEGER, line INTEGER, ts TEXT, hash TEXT, subject TEXT, dir TEXT);
            CREATE INDEX commits_fid ON commits(fid, line);
            CREATE TABLE lines(id INTEGER PRIMARY KEY, fid INTEGER, line INTEGER, role TEXT, ts TEXT, text TEXT);
            CREATE INDEX lines_fid ON lines(fid, line);
            CREATE INDEX lines_role ON lines(role, ts);
            CREATE TABLE cache(kind TEXT, path TEXT, data TEXT, PRIMARY KEY(kind, path));
            CREATE VIRTUAL TABLE fts USING fts5(text, content='lines', content_rowid='id', tokenize='trigram');
            CREATE TRIGGER lines_ai AFTER INSERT ON lines WHEN new.role <> '工具' BEGIN INSERT INTO fts(rowid, text) VALUES (new.id, new.text); END;
            CREATE TRIGGER lines_ad AFTER DELETE ON lines WHEN old.role <> '工具' BEGIN INSERT INTO fts(fts, rowid, text) VALUES('delete', old.id, old.text); END;
            INSERT OR REPLACE INTO meta VALUES('schema', '\(schemaVersion)');
            """)
            // 删行、换行空出来的页不留在文件里（旧索引有三成是空页）：结构换了的这次整理一遍，之后每次更新完还回去
            try db.exec("PRAGMA auto_vacuum=INCREMENTAL; VACUUM;")
            // 以前各写一个 JSON 文件的缓存，现在在 cache 表里
            for name in ["会话列表缓存2.json", "总览缓存7.json", "存储缓存.json"] { try? FileManager.default.removeItem(at: EchoLibrary.supportDir.appendingPathComponent(name)) }
        }
        return db
    }

    /// waiting：只在 iCloud 云端、这次没做的文件
    struct UpdateResult { var changed = 0; var removed = 0; var total = 0; var seconds = 0.0; var waiting: [String] = [] }

    /// 增量更新：大小、修改时间或所在电脑变了的备份文件重做（备份位置改到上一级后，同一个文件归到的电脑会变），备份里没有了的删掉。
    /// 备份文件只在末尾变长的（开头、上次末尾的校验对得上），索引里只换新增的行，原有的行不删不重插（一个大会话几千行，删了重插要一秒）；
    /// 分段和提交还是按整个会话重算（一个版本的最后一次提交可能在新增的行里，前面的分段会变）。整理会话多个文件同时做，写库在一个事务里
    @discardableResult
    static func update(backupRoot: URL, sessions given: [EchoSession]? = nil) throws -> UpdateResult {
        try update(given ?? EchoLibrary.scan(backupRoot: backupRoot), skipCloud: false)
    }

    /// 应用里用：只在 iCloud 云端的文件先不做，索引里原有的留着，下载完再做（见 EchoCloud）
    @discardableResult
    static func update(_ scan: EchoScanResult) throws -> UpdateResult {
        try update(scan.sessions, keep: scan.waiting, skipCloud: true)
    }

    private static func update(_ sessions: [EchoSession], keep keepPaths: [String] = [], skipCloud: Bool) throws -> UpdateResult {
        let t0 = Date()
        let db = try open()
        try db.exec("PRAGMA busy_timeout=60000")   // 回响和 ech 可能同时更新：后来的等先来的写完（整库重建要几十秒），不直接报错
        var old: [String: (size: Int, mtime: Double, computer: String, title: String, cwd: String, lines: Int, sig: String)] = [:]
        try db.rows("SELECT path, size, mtime, computer, title, cwd, lines, sig FROM files") {
            old[$0.text(0)] = ($0.int(1), $0.double(2), $0.text(3), $0.text(4), $0.text(5), $0.int(6), $0.text(7))
        }
        let fm = FileManager.default
        var todo: [(s: EchoSession, size: Int, mtime: Double, from: Int)] = []   // from：从第几行起是新增的，0 是整个重做
        var keep = Set(keepPaths), waiting: [String] = []
        var renamed: [(path: String, title: String, cwd: String)] = []   // 文件没变，标题或文件夹变了（改名、移动记录、Codex 里改的名字）：只改这两项，不重新整理
        for s in sessions {
            let a = try? fm.attributesOfItem(atPath: s.url.path)
            let size = (a?[.size] as? NSNumber)?.intValue ?? 0
            let mtime = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            keep.insert(s.url.path)
            if let o = old[s.url.path], o.size == size, o.mtime == mtime, o.computer == s.computer {
                if o.title != s.displayTitle || o.cwd != s.projectPath { renamed.append((s.url.path, s.displayTitle, s.projectPath)) }
                continue
            }
            if skipCloud, EchoCloud.isPlaceholder(s.url.path) { waiting.append(s.url.path); continue }
            var from = 0
            if let o = old[s.url.path], o.computer == s.computer, o.lines > 0, !o.sig.isEmpty, size > o.size, signature(s.url, upTo: o.size) == o.sig { from = o.lines + 1 }
            todo.append((s, size, mtime, from))
        }
        struct Built { var s: EchoSession; var size: Int; var mtime: Double; var from: Int; var rows: [Row]; var segs: [Seg]; var commits: [CommitRow]; var lines: Int; var sig: String }
        let built: [Built?] = EchoParallel.map(todo) { x in
            guard let turns = try? EchoExport.conversation(x.s.url, computer: x.s.computer).turns else { return nil }
            var n = 0
            try? EchoLines.each(x.s.url) { _ in n += 1 }
            return Built(s: x.s, size: x.size, mtime: x.mtime, from: x.from, rows: rows(turns), segs: segments(turns), commits: commits(turns, cwd: x.s.meta.cwd),
                         lines: n, sig: signature(x.s.url, upTo: x.size) ?? "")
        }
        EchoCloud.download(waiting)
        var r = UpdateResult(total: sessions.count, waiting: waiting)
        // 先占住写锁再看库里现在有哪些文件：另一个进程刚更新过的，按它写的行来删、来换，不会撞上「路径不能重复」
        try db.exec("BEGIN IMMEDIATE")
        do {
            var ids: [String: Int] = [:]
            try db.rows("SELECT id, path FROM files") { ids[$0.text(1)] = $0.int(0) }
            let delLines = try db.prepare("DELETE FROM lines WHERE fid=?"), delSegs = try db.prepare("DELETE FROM segs WHERE fid=?")
            let delFile = try db.prepare("DELETE FROM files WHERE id=?"), delCommits = try db.prepare("DELETE FROM commits WHERE fid=?")
            func drop(_ id: Int) throws { try delLines.run([id]); try delSegs.run([id]); try delCommits.run([id]); try delFile.run([id]) }
            for (path, id) in ids where !keep.contains(path) { try drop(id); r.removed += 1 }
            let retitle = try db.prepare("UPDATE files SET title=?, cwd=? WHERE path=?")
            for x in renamed { try retitle.run([x.title, x.cwd, x.path]) }
            let insFile = try db.prepare("INSERT INTO files(path, size, mtime, sid, app, computer, title, cwd, start, end, lines, sig) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)")
            let updFile = try db.prepare("UPDATE files SET size=?, mtime=?, title=?, cwd=?, start=?, end=?, lines=?, sig=? WHERE id=?")
            let delTail = try db.prepare("DELETE FROM lines WHERE fid=? AND line>=?")
            let insLine = try db.prepare("INSERT INTO lines(fid, line, role, ts, text) VALUES(?,?,?,?,?)")
            let insSeg = try db.prepare("INSERT INTO segs(fid, n, l0, l1, t0, t1, head, kind) VALUES(?,?,?,?,?,?,?,?)")
            let insCommit = try db.prepare("INSERT INTO commits(fid, line, ts, hash, subject, dir) VALUES(?,?,?,?,?,?)")
            for case let b? in built {
                let s = b.s, start = b.segs.first?.t0 ?? "", end = b.segs.last?.t1 ?? ""
                let fid: Int
                if b.from > 0, let id = ids[s.url.path] {
                    // 只换新增的行：先删掉库里这一行以后的（另一个进程可能已经写过），分段和提交整个换
                    fid = id
                    try delTail.run([fid, b.from]); try delSegs.run([fid]); try delCommits.run([fid])
                    try updFile.run([b.size, b.mtime, s.displayTitle, s.projectPath, start, end, b.lines, b.sig, fid])
                } else {
                    if let id = ids[s.url.path] { try drop(id) }
                    try insFile.run([s.url.path, b.size, b.mtime, s.sessionId, s.app.rawValue, s.computer, s.displayTitle, s.projectPath, start, end, b.lines, b.sig])
                    fid = Int(db.lastID)
                }
                for x in b.rows where x.line >= b.from { try insLine.run([fid, x.line, x.role, x.ts, x.text]) }
                for x in b.segs { try insSeg.run([fid, x.n, x.l0, x.l1, x.t0, x.t1, x.head, x.kind]) }
                for x in b.commits { try insCommit.run([fid, x.line, x.ts, x.hash, x.subject, x.dir]) }
                r.changed += 1
            }
            try db.exec("INSERT OR REPLACE INTO meta VALUES('updated', '\(Date().timeIntervalSince1970)')")
            try db.exec("COMMIT")
        } catch {
            try? db.exec("ROLLBACK")
            throw error
        }
        // 全文索引一次次增删后碎片很多（11-30 实测重建完 205 MB，整理后 55 MB）：重建了一大批、或一天没整理过时整理一次（约 3 秒），再把空页还给磁盘
        var optimized = 0.0
        try? db.rows("SELECT v FROM meta WHERE k='optimized'") { optimized = Double($0.text(0)) ?? 0 }
        let now = Date().timeIntervalSince1970
        if r.changed >= 100 || (r.changed > 0 && now - optimized > 86400) {
            try? db.exec("INSERT INTO fts(fts) VALUES('optimize'); INSERT OR REPLACE INTO meta VALUES('optimized', '\(now)')")
        }
        try? db.exec("PRAGMA incremental_vacuum")
        r.seconds = Date().timeIntervalSince(t0)
        return r
    }

    /// 文件前 n 个字节的校验：开头 64 KB 和第 n 个字节往前 4 KB 各一个。第 n 个字节不是换行（停在半行）时没有，下次整个重做。
    /// 备份文件只在末尾追加时，前 n 个字节不变，校验对得上；清理换过占位、整份重写过的，对不上
    static func signature(_ url: URL, upTo n: Int) -> String? {
        guard n > 0, let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let headLen = min(65536, n), tailAt = max(0, n - 4096)
        guard let head = try? fh.read(upToCount: headLen), head.count == headLen,
              (try? fh.seek(toOffset: UInt64(tailAt))) != nil, let tail = try? fh.read(upToCount: n - tailAt), tail.count == n - tailAt,
              tail.last == 0x0A else { return nil }
        return String(EchoHash.fnv(head), radix: 36) + "-" + String(EchoHash.fnv(tail), radix: 36)
    }

    /// 上次更新索引的时间
    static func updated(_ db: EchoDB) -> Date? {
        var v: Double?
        try? db.rows("SELECT v FROM meta WHERE k='updated'") { v = Double($0.text(0)) }
        return v.map { Date(timeIntervalSince1970: $0) }
    }
}

// MARK: 按文件的缓存

/// 会话列表、总览、存储页各自从备份文件读出的结果（kind 分开），按文件路径存在索引库的 cache 表里；值里自己带着文件的大小和修改时间，
/// 用的地方比对，没变就不再读。索引结构换了整个重建时一起清空
enum EchoCache {
    static func load<T: Decodable>(_ kind: String, as: T.Type) -> [String: T] {
        guard let db = try? EchoIndex.open() else { return [:] }
        try? db.exec("PRAGMA busy_timeout=60000")
        let dec = JSONDecoder()
        var out: [String: T] = [:]
        try? db.rows("SELECT path, data FROM cache WHERE kind=?", [kind]) { r in
            if let v = try? dec.decode(T.self, from: Data(r.text(1).utf8)) { out[r.text(0)] = v }
        }
        return out
    }

    /// 这一类整个换成 all（不在里面的去掉）
    static func save<T: Encodable>(_ kind: String, _ all: [String: T]) {
        guard let db = try? EchoIndex.open() else { return }
        try? db.exec("PRAGMA busy_timeout=60000")
        let enc = JSONEncoder()
        do {
            try db.exec("BEGIN IMMEDIATE")
            try db.prepare("DELETE FROM cache WHERE kind=?").run([kind])
            let ins = try db.prepare("INSERT INTO cache(kind, path, data) VALUES(?,?,?)")
            for (path, v) in all { if let d = try? enc.encode(v) { try ins.run([kind, path, String(decoding: d, as: UTF8.self)]) } }
            try db.exec("COMMIT")
        } catch { try? db.exec("ROLLBACK") }
    }
}

// MARK: 按关键词找（ech find 和左栏的搜索共用）

extension EchoIndex {
    struct Hit {
        var fid: Int, line: Int
        var role: String, ts: String, text: String
        var title: String, computer: String, app: String, sid: String, path: String
    }

    /// 把共享索引挂到这个连接上（叫 sh）：本机 Claude Code 的对话从它找。没有、表结构不认得时返回 false，照旧只找备份索引
    static func attachShared(_ db: EchoDB) -> Bool {
        var has = false
        try? db.rows("PRAGMA database_list") { if $0.text(1) == "sh" { has = true } }
        if has { return true }
        guard (try? EchoShared.open(readonly: true)) != nil else { return false }
        return (try? db.prepare("ATTACH DATABASE ? AS sh").run([EchoShared.url.path])) != nil
    }

    /// 关键词拆成几个词（空格、全角空格分开，几个都要有）
    static func terms(_ q: String) -> [String] {
        q.split(whereSeparator: { $0 == " " || $0 == "　" }).map(String.init)
    }

    /// 摘句时围着哪个词：先取 3 个字以上的（走全文索引的），没有就取第一个
    static func anchor(_ q: String) -> String {
        let t = terms(q)
        return t.first { $0.count >= 3 } ?? t.first ?? q
    }

    /// 关键词附近的一截（ech find 和左栏搜索共用）：前面留 before 个字、后面留 after 个字，换行换成空格；
    /// strip 时去掉 Markdown 的加粗、代码符号、表格竖线和标题井号，空白合成一个。没有这个词时取开头
    static func snippet(_ text: String, around q: String, before: Int, after: Int, strip: Bool = false) -> String {
        var flat = text.replacingOccurrences(of: "\n", with: " ")
        if strip {
            let plain = text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "|", with: " ").replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "#{1,6} ", with: "", options: .regularExpression)
            flat = plain.split(whereSeparator: { $0 == "\n" || $0 == " " || $0 == "\t" }).joined(separator: " ")
        }
        guard !q.isEmpty, let r = flat.range(of: q, options: .caseInsensitive) else { return String(flat.prefix(before + after)) }
        let s = flat.index(r.lowerBound, offsetBy: -before, limitedBy: flat.startIndex) ?? flat.startIndex
        let e = flat.index(r.upperBound, offsetBy: after, limitedBy: flat.endIndex) ?? flat.endIndex
        return (s > flat.startIndex ? "…" : "") + flat[s..<e] + (e < flat.endIndex ? "…" : "")
    }

    /// 找含这几个词的行，按时间从近到远。3 个字以上的词走全文索引（trigram 至少 3 个字），短的逐行比对（约 0.5 秒）；
    /// 全文索引只收对话，要找工具调用时（roles 含「工具」或为 nil）工具调用那些行逐行比对
    /// roles 只找这几种行（我、AI、总结…），nil 是全部；byRole 时按 roles 的先后排，同一种再按时间从近到远
    /// files 只在这几个会话文件里找（nil 是全部）；from、until 是 UTC 时间的起止（「2026-11-15T16:00:00」，含起不含止）
    static func search(_ db: EchoDB, _ q: String, limit: Int, app: String? = nil, files: Set<Int>? = nil, from: String? = nil, until: String? = nil, roles: [String]? = nil, byRole: Bool = false) throws -> [Hit] {
        let ts = terms(q)
        let long = ts.filter { $0.count >= 3 }, short = ts.filter { $0.count < 3 }
        guard !ts.isEmpty, files?.isEmpty != true else { return [] }
        // 各部分共用的条件
        var cond = "", condArgs: [Any?] = []
        for t in short { cond += " AND l.text LIKE ?"; condArgs.append("%" + t + "%") }
        if let app { cond += " AND f.app = ?"; condArgs.append(app) }
        if let files { cond += " AND l.fid IN (" + files.sorted().map(String.init).joined(separator: ",") + ")" }
        if let from { cond += " AND l.ts >= ?"; condArgs.append(from) }
        if let until { cond += " AND l.ts < ?"; condArgs.append(until) }
        if let roles, !roles.isEmpty { cond += " AND l.role IN (" + roles.map { _ in "?" }.joined(separator: ",") + ")"; condArgs += roles.map { $0 } }
        let cols = "SELECT l.fid, l.line, l.role, l.ts, l.text, f.title, f.computer, f.app, f.sid, f.path FROM "
        let match = long.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: " ")
        // 本机接入共享索引的来源（如 Claude Code、Antigravity）在共享索引里有的，对话从共享索引取（刚写的也有）；备份索引里这些会话的对话行不再算，工具调用照旧从备份索引找
        let me = EchoPrefs.computerName
        let sharedApps = EchoProviders.all.filter(\.caps.supportsSharedIndex).map(\.source.rawValue)
        let appIn = sharedApps.map { "'\($0)'" }.joined(separator: ",")
        let shared = !sharedApps.isEmpty && (app == nil || sharedApps.contains(app!)) ? attachShared(db) : false
        if shared { cond += " AND NOT (l.role <> '工具' AND f.app IN (\(appIn)) AND f.computer = ? AND f.sid IN (SELECT sid FROM sh.src))"; condArgs.append(me) }
        var parts: [String] = [], args: [Any?] = []
        if long.isEmpty {
            parts.append(cols + "lines l JOIN files f ON f.id = l.fid WHERE 1" + cond); args += condArgs
        } else {
            let tools = roles?.contains("工具") ?? true, talk = roles?.contains { $0 != "工具" } ?? true
            if talk {
                parts.append(cols + "fts JOIN lines l ON l.id = fts.rowid JOIN files f ON f.id = l.fid WHERE fts MATCH ?" + cond)
                args.append(match)
                args += condArgs
            }
            if tools {
                parts.append(cols + "lines l JOIN files f ON f.id = l.fid WHERE l.role = '工具'" + long.map { _ in " AND l.text LIKE ?" }.joined() + cond)
                args += long.map { "%" + $0 + "%" } + condArgs
            }
        }
        // 共享索引这一部分：还没备份过的会话（备份索引里没有）也找，fid 写成负的、标题空着；未备份时按路径后缀区分来源
        let kinds = EchoShared.roleOfKind.filter { roles?.contains($0.value) ?? true }.keys.sorted()
        if shared, !kinds.isEmpty {
            let appExpr = "COALESCE(f.app, CASE WHEN s.path LIKE '%/transcript_full.jsonl' THEN 'antigravity' ELSE 'claude' END)"
            var sc = " AND t.kind IN (" + kinds.map { "'\($0)'" }.joined(separator: ",") + ")", sa: [Any?] = []
            for t in short { sc += " AND t.text LIKE ?"; sa.append("%" + t + "%") }
            if let app { sc += " AND \(appExpr) = ?"; sa.append(app) }
            if let files { sc += " AND f.id IN (" + files.sorted().map(String.init).joined(separator: ",") + ")" }
            if let from { sc += " AND t.ts >= ?"; sa.append(from) }
            if let until { sc += " AND t.ts < ?"; sa.append(until) }
            let role = "CASE t.kind " + EchoShared.roleOfKind.sorted { $0.key < $1.key }.map { "WHEN '\($0.key)' THEN '\($0.value)' " }.joined() + "END"
            let sel = "SELECT COALESCE(f.id, -s.id), t.line, \(role), t.ts, t.text, COALESCE(f.title, ''), ?, \(appExpr), s.sid, COALESCE(f.path, s.path) FROM "
            let join = " JOIN sh.src s ON s.id = t.src LEFT JOIN files f ON f.sid = s.sid AND f.app IN (\(appIn)) AND f.computer = ?"
            if long.isEmpty { parts.append(sel + "sh.talk t" + join + " WHERE 1" + sc); args += [me, me] + sa }
            else { parts.append(sel + "sh.talk_fts JOIN sh.talk t ON t.id = talk_fts.rowid" + join + " WHERE talk_fts MATCH ?" + sc); args += [me, me, match] + sa }
        }
        var sql = "SELECT * FROM (" + parts.joined(separator: " UNION ALL ") + ") ORDER BY "
        if byRole, let roles, !roles.isEmpty {
            sql += "CASE role " + roles.indices.map { "WHEN ? THEN \($0) " }.joined() + "END, "
            args += roles.map { $0 }
        }
        sql += "ts DESC LIMIT ?"
        args.append(limit)
        var hits: [Hit] = []
        try db.rows(sql, args) { s in
            hits.append(Hit(fid: s.int(0), line: s.int(1), role: s.text(2), ts: s.text(3), text: s.text(4),
                            title: s.text(5), computer: s.text(6), app: s.text(7), sid: s.text(8), path: s.text(9)))
        }
        return hits
    }
}

// MARK: 左栏搜索的规则（界面在 EchoSearch.swift）

struct EchoSearchGroup: Identifiable {
    let session: EchoSession
    var hits: [EchoIndex.Hit]
    var titleHit = false               // 会话名里有关键词
    var id: String { session.id }
}

enum EchoSearchText {
    static let limit = 300
    static let roles = ["我", "回顾", "总结", "AI"]   // 先后：我说的 > 回顾、总结 > AI（回顾是 Claude 写的阶段小结，排在压缩摘要前）

    /// 会话名里几个词都有
    static func matches(_ title: String, _ q: String) -> Bool {
        let t = EchoIndex.terms(q)
        return !t.isEmpty && t.allSatisfy { title.range(of: $0, options: .caseInsensitive) != nil }
    }

    /// 分组排先后：会话名命中的在前（按最后使用时间）；其余按它第一处命中出现的先后，hits 已经按「我 > 总结 > AI、同类从近到远」排好
    static func rank(titled: [EchoSession], hits: [EchoIndex.Hit], byPath: [String: EchoSession]) -> [EchoSearchGroup] {
        var order: [String] = [], map: [String: EchoSearchGroup] = [:]
        for s in titled { order.append(s.id); map[s.id] = EchoSearchGroup(session: s, hits: [], titleHit: true) }
        for h in hits {
            guard let s = byPath[URL(fileURLWithPath: h.path).standardizedFileURL.path] else { continue }
            if map[s.id] == nil { order.append(s.id); map[s.id] = EchoSearchGroup(session: s, hits: []) }
            map[s.id]!.hits.append(h)
        }
        return order.map { map[$0]! }
    }

    /// 关键词附近的一截：前面留 12 个字，后面接着写，左栏两行放得下关键词
    static func cut(_ text: String, around q: String) -> String {
        EchoIndex.snippet(text, around: q, before: 12, after: 80, strip: true)
    }

    /// 要标出来的几处：整句出现时标整句；否则逐个词标，单个字不标（「B」会标出一堆不相干的字母）
    static func marks(_ text: String, _ q: String) -> [Range<String.Index>] {
        let whole = text.range(of: q, options: .caseInsensitive) != nil
        var out: [Range<String.Index>] = []
        for t in whole ? [q] : EchoIndex.terms(q).filter({ $0.count >= 2 }) {
            var from = text.startIndex
            while from < text.endIndex, let r = text.range(of: t, options: .caseInsensitive, range: from..<text.endIndex) {
                out.append(r); from = r.upperBound
            }
        }
        return out
    }
}
