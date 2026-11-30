// 总览的数：每个会话每天的我的消息、AI 干活时长、各模型的 Token；每个项目的 Git 提交；删掉的会话留下的统计。
// 只读：会话读备份，Git 只跑 log。整理成 JSON 交给 Web/overview.js 算周、比较、折合美元（单价在 Web/prices.json）。
// 口径见 设计/总览/说明.md「数怎么算」。
import Foundation

/// 一个会话一天的数
struct EchoDayStat: Codable, Equatable {
    var m = 0                         // 我的消息条数
    var ms = 0.0                      // AI 干活毫秒数（turn_duration 相加）
    var lg = 0.0                      // 最长一轮毫秒数
    var k: [String: [Double]] = [:]   // 模型 → [输入, 输出, 读缓存, 写缓存 5 分钟, 写缓存 1 小时]
    var a = 0.0                       // 这天第一条、最后一条记录的时间（秒），用来把提交归到会话
    var b = 0.0
}

/// 删掉的会话留下的统计：只有按天的数和几项会话信息，没有对话内容。删会话前记下，总览照算
struct EchoDeletedSession: Codable, Equatable {
    var sid: String                   // 会话 ID
    var t: String                     // 标题
    var cwd: String                   // 会话目录
    var c: String                     // 电脑
    var deleted: String               // 删除时间（ISO 8601）
    var days: [String: EchoDayStat]
    var g: [String]? = nil            // 会话里做的提交（EchoIndex.commitKeys：提交号前 7 位、「m:」加说明），总览按它把提交挂到会话上
}

/// 已删除统计：每台电脑一个文件 <备份目录>/<电脑名>/已删除统计.json，只有这台电脑写（只能删本机的会话），读的时候各台合起来
enum EchoDeleted {
    private struct File: Codable { var sessions: [EchoDeletedSession] = [] }

    static func url(_ computerDir: URL) -> URL { computerDir.appendingPathComponent("已删除统计.json") }

    static func load(_ computerDir: URL) -> [EchoDeletedSession] {
        (try? Data(contentsOf: url(computerDir))).flatMap { try? JSONDecoder().decode(File.self, from: $0) }?.sessions ?? []
    }

    static func loadAll(_ backupRoot: URL) -> [EchoDeletedSession] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: backupRoot, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return dirs.flatMap(load)
    }

    /// 加进这台电脑的记录，同一个会话（删了、放回、又删）只留最新一条。先写临时文件再改名，写到一半不会坏
    static func add(_ list: [EchoDeletedSession], _ computerDir: URL) throws {
        guard !list.isEmpty else { return }
        let ids = Set(list.map(\.sid))
        let all = load(computerDir).filter { !ids.contains($0.sid) } + list
        try FileManager.default.createDirectory(at: computerDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try enc.encode(File(sessions: all)).write(to: url(computerDir), options: .atomic)
    }

    /// 删掉某些会话的统计（总览里就不算了）：每台电脑的已删除统计里都找，id 是「电脑/会话 ID」
    static func forget(_ ids: Set<String>, _ backupRoot: URL) {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: backupRoot, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        for d in dirs {
            let all = load(d)
            let kept = all.filter { !ids.contains($0.c + "/" + $0.sid) }
            guard kept.count != all.count else { continue }
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            try? enc.encode(File(sessions: kept)).write(to: url(d), options: .atomic)
        }
    }

    /// 从备份读出这个会话按天的数
    static func make(_ s: EchoSession, at date: Date = Date()) throws -> EchoDeletedSession {
        let days = try EchoStats.readAll(s.url).days
        // 删掉以后索引里就没有这个会话了：它做过哪些提交在这里记下
        let turns = (try? EchoExport.conversation(s.url, computer: s.computer))?.turns ?? []
        let g = EchoIndex.commitKeys(EchoIndex.commits(turns, cwd: s.meta.cwd))
        return EchoDeletedSession(sid: s.sessionId, t: s.displayTitle, cwd: s.projectPath,
                                  c: s.computer, deleted: ISO8601DateFormatter().string(from: date), days: days, g: g.isEmpty ? nil : g)
    }
}

/// 一个仓库上次的 git log 结果：key 是起始日期加各分支指向的提交
struct GitLogCache: Codable { var key: String; var log: String; var root: String? }

private struct EchoStatsCache: Codable {
    /// r：会话里每次请求的 ID（Claude 的 requestId、Codex 的 response_id），总览按它去掉几个会话里重复的请求；
    /// dk、dd：去掉重复以后的按天统计和当时去掉的是哪些（dk 是它们的校验），文件和要去掉的都没变就不再重读；
    /// off、sig、sub：Claude 会话读到了第几个字节、那一段的校验、子代理记录的状态。备份只在末尾接了新行、子代理没变时，只读新接的行（EchoAppend 那样）
    struct Entry: Codable {
        var stamp: EchoFileStamp; var days: [String: EchoDayStat]; var r: [String]?; var dk: String?; var dd: [String: EchoDayStat]?
        var off: Int64?; var sig: String?; var sub: EchoFileStamp?
    }
    var entries: [String: Entry] = [:]
}

enum EchoStats {
    private static let needleUser = Array("\"type\":\"user\"".utf8)
    private static let needleAsst = Array("\"type\":\"assistant\"".utf8)
    private static let needleUsage = Array("\"usage\"".utf8)
    private static let needleTurn = Array("\"turn_duration\"".utf8)
    private static let needleQueued = Array("\"queued_command\"".utf8)   // 你在 AI 干活时插进来的消息，也算我的消息

    /// 本机时区的「年-月-日」
    static func dayKey(_ ts: String) -> String? {
        guard let t = epoch(ts) else { return nil }
        var offsets: [Int: Int] = [:]
        return localDay(t, &offsets)
    }

    static func epoch(_ s: String) -> Double? { EchoTime.parse(s)?.timeIntervalSince1970 }

    /// 秒数对应的本地「年-月-日」：时区偏移按小时缓存在调用方（夏令时也对），日期自己算
    static func localDay(_ t: Double, _ offsets: inout [Int: Int]) -> String {
        let hour = Int((t / 3600).rounded(.down))
        let off: Int
        if let o = offsets[hour] { off = o } else {
            off = TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: t))
            offsets[hour] = off
        }
        let z = Int(((t + Double(off)) / 86400).rounded(.down)) + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let y = yoe + era * 400 + (m <= 2 ? 1 : 0)
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    private static let needleToolResult = Array("\"tool_result\"".utf8)
    private static let kType = RawJSON.quoted("type"), kTs = RawJSON.quoted("timestamp"), kMessage = RawJSON.quoted("message")
    private static let kUsage = RawJSON.quoted("usage"), kModel = RawJSON.quoted("model"), kRequestId = RawJSON.quoted("requestId")
    private static let kId = RawJSON.quoted("id"), kUuid = RawJSON.quoted("uuid"), kSubtype = RawJSON.quoted("subtype"), kDuration = RawJSON.quoted("durationMs")
    private static let kCacheCreation = RawJSON.quoted("cache_creation")

    static func read(_ url: URL) throws -> [String: EchoDayStat] { try readAll(url).days }

    /// Claude 会话的子代理记录：<会话 ID>/subagents/agent-*.jsonl（Agent 工具派出去的，Token 记在这里，主会话文件里没有）
    static func subagentFiles(_ url: URL) -> [URL] {
        let dir = url.deletingPathExtension().appendingPathComponent("subagents")
        let list = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        return list.filter { $0.pathExtension == "jsonl" }.sorted { $0.path < $1.path }
    }

    /// 总览缓存认的文件状态：会话文件加上子代理记录（子代理写完时主会话不一定变）
    static func stamp(_ url: URL) -> EchoFileStamp? {
        guard var s = fileStamp(url) else { return nil }
        let x = subStamp(url)
        s.size += x.size
        s.mtime = max(s.mtime, x.mtime)
        return s
    }

    static func fileStamp(_ u: URL) -> EchoFileStamp? {
        guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
        return EchoFileStamp(size: Int64(v.fileSize ?? 0), mtime: v.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }

    /// 子代理记录合起来的状态（没有时是 0）
    static func subStamp(_ url: URL) -> EchoFileStamp {
        var s = EchoFileStamp(size: 0, mtime: 0)
        for f in subagentFiles(url) {
            guard let x = fileStamp(f) else { continue }
            s.size += x.size
            s.mtime = max(s.mtime, x.mtime)
        }
        return s
    }

    /// git commit -m "说明"、-qm '说明'、-m "$(cat <<'EOF' 说明 …"：取说明
    /// heredoc（<<EOF … EOF）：命令里先把它的内容换成等长的空格再找 git commit，脚本里写到的 git commit 不算；说明写在 heredoc 里的从这里取
    private static let heredoc = try! NSRegularExpression(pattern: #"<<-?\s*['"]?(\w+)['"]?[^\n]*\n([\s\S]*?)\n\s*\1(?=\s|\)|"|$)"#)
    /// 真的 git commit 命令：在开头，或跟在 && || ; | 换行后面，Codex 写在脚本字符串里的还可以跟在引号、括号、字面的 \n 后面
    /// （git 和 commit 之间可以有 -c 设置、-C 文件夹）
    private static let commitCmd = try! NSRegularExpression(pattern: #"(?:^|&&|\|\||;|\||\n|\\n|["'`(])\s*git\b(?:\s+-[cC]\s+(?:"[^"\n]*"|'[^'\n]*'|\S+))*\s+commit\b"#)
    /// 这条命令到哪结束：下一个 && || ; 换行
    private static let cmdEnd = try! NSRegularExpression(pattern: #"&&|\|\||;|\n"#)
    private static let msgArg = try! NSRegularExpression(pattern: #"\s-[a-zA-Z]*m\s*(?:"((?:[^"\\]|\\.)*)"|'([^']*)')"#)

    /// 提交说明的第一行、去掉首尾空白后的前 30 个字：会话里的 git commit 命令和 git log 的说明都按这个对
    static func commitKey(_ msg: String) -> String {
        String((msg.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? "").trimmed.prefix(30))
    }

    /// 一条命令里 git commit 的说明原文（-m "…"、-m '…'、heredoc 的第一行）
    static func commitTexts(in cmd: String) -> [String] { commitMatches(in: cmd).map(\.text) }

    /// 同上，带上每次提交在命令里的位置（说明结束的地方：前面可能连着别的 git 命令，开头不准），按提交时所在的文件夹分时用。
    /// 说明取 -m "…"、-m '…'；-m 里套 heredoc（"$(cat <<'EOF' …）、-F - 跟 heredoc 的取 heredoc 的内容
    static func commitMatches(in cmd: String) -> [(at: Int, text: String)] {
        guard cmd.contains("commit") else { return [] }
        let ns = cmd as NSString, all = NSRange(location: 0, length: ns.length)
        let docs = heredoc.matches(in: cmd, range: all).map { (body: $0.range(at: 2), text: ns.substring(with: $0.range(at: 2))) }
        let bare = NSMutableString(string: cmd)
        for d in docs.reversed() { bare.replaceCharacters(in: d.body, with: String(repeating: " ", count: d.body.length)) }
        let b = bare as String, bns = bare as NSString
        return commitCmd.matches(in: b, range: NSRange(location: 0, length: bns.length)).compactMap { c -> (at: Int, text: String)? in
            let from = c.range.upperBound
            let end = cmdEnd.firstMatch(in: b, range: NSRange(location: from, length: bns.length - from))?.range.location ?? bns.length
            let seg = NSRange(location: from, length: end - from)
            let doc = docs.first { $0.body.location >= from }   // 这条命令后面最近的 heredoc
            // -m 要在这条命令里开头，说明本身可以跨行
            if let m = msgArg.firstMatch(in: b, range: NSRange(location: from, length: bns.length - from)), m.range.location < end {
                let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
                let raw = ns.substring(with: r)
                if raw.hasPrefix("$(cat"), let doc { return (doc.body.upperBound, doc.text) }
                if raw.hasPrefix("$") { return nil }   // 说明是变量、$(printf …) 算出来的，原文里看不出写了什么
                return (m.range.upperBound, m.range(at: 1).location != NSNotFound ? raw.replacingOccurrences(of: "\\\"", with: "\"") : raw)
            }
            if bns.substring(with: seg).contains("<<"), let doc { return (doc.body.upperBound, doc.text) }   // -F - <<EOF
            return nil
        }
    }

    /// 读一个会话文件，按天汇总。同一次回复拆成几行记录，按 requestId 去重。
    /// 子代理的 Token 算进这个会话（按子代理记录里的时间归到哪天）；我的消息、AI 干活时长只看主会话。
    /// skip：这几次请求、这几条消息已经算在别的会话里了（复制、分叉出来的会话带着原会话的记录），Token、我的消息、AI 干活时长、起止时间都不再算。
    /// ids 是读到的全部请求 ID，加上我的消息、插话、AI 干活时长那几行的 uuid。
    /// 只取要用的几个字段：用保留原文的解析器（RawJSON，不建字典），只有不带工具结果的用户消息才完整解析，判断是不是人打的字
    /// from、days、seen：接着上次读到的地方往下读（只读末尾新接的行），上次的按天统计和读到的 ID 接着累加；这时子代理记录不读（没变）
    static func readAll(_ url: URL, skip: Set<String> = [], from: UInt64 = 0, days start: [String: EchoDayStat] = [:], seen ids: Set<String> = []) throws -> (days: [String: EchoDayStat], ids: Set<String>) {
        if try EchoExport.isCodexFile(url) { return try readCodex(url, skip: skip) }
        var days = start, seen = ids, uids = Set<String>(), offsets: [Int: Int] = [:]
        var skipping = false   // 上一条记下的行算在别的会话里：紧跟着的工具输出也不算起止时间
        func str(_ v: RawJSON?) -> String? { v?.stringRaw.flatMap { EchoSlim.decode($0) } }
        func num(_ v: RawJSON?) -> Double {
            guard case .scalar(let b)? = v else { return 0 }
            return Double(String(decoding: b, as: UTF8.self)) ?? 0
        }
        func rid(_ j: RawJSON) -> String { str(j[kRequestId]) ?? str(j[kMessage]?[kId]) ?? UUID().uuidString }
        /// 一次回复的 Token：同一个 requestId 只算一次，skip 里的不算
        func usage(_ j: RawJSON, _ day: String) {
            guard let msg = j[kMessage], let u = msg[kUsage], case .object = u else { return }
            let rid = rid(j)
            guard seen.insert(rid).inserted, !skip.contains(rid) else { return }
            let model = str(msg[kModel]) ?? "?"
            guard model != "<synthetic>" else { return }
            func n(_ k: String) -> Double { num(u[RawJSON.quoted(k)]) }
            let cc = u[kCacheCreation]
            var w5 = num(cc?[RawJSON.quoted("ephemeral_5m_input_tokens")])
            let w1 = num(cc?[RawJSON.quoted("ephemeral_1h_input_tokens")])
            w5 += max(0, n("cache_creation_input_tokens") - w5 - w1)
            let add = [n("input_tokens"), n("output_tokens"), n("cache_read_input_tokens"), w5, w1]
            var s = days[day, default: .init()]
            s.k[model] = zip(s.k[model] ?? [0, 0, 0, 0, 0], add).map { $0 + $1 }
            days[day] = s
        }
        try EchoLines.each(url, from: from) { line in
            let b = EchoLines.trim(line)
            let isUser = EchoLines.has(b, needleUser)
            let isUsage = !isUser && EchoLines.has(b, needleAsst) && EchoLines.has(b, needleUsage)
            let isTurn = !isUser && !isUsage && EchoLines.has(b, needleTurn)
            let isQueued = !isUser && !isUsage && !isTurn && EchoLines.has(b, needleQueued)
            guard isUser || isUsage || isTurn || isQueued, let j = RawJSON.parse(b),
                  let ts = str(j[kTs]), let t = epoch(ts) else { return }
            // 算在别的会话里的行：请求按 requestId，其余按 uuid；工具输出跟着前一条
            let tool = isUser && EchoLines.has(b, needleToolResult)
            if isUsage {
                let r = rid(j)
                if skip.contains(r) { seen.insert(r); skipping = true; return }
            } else if !tool, let u = str(j[kUuid]) {
                uids.insert(u)
                if skip.contains(u) { skipping = true; return }
            }
            if tool { if skipping { return } } else { skipping = false }
            let day = localDay(t, &offsets)
            var span = days[day, default: .init()]
            span.a = span.a == 0 ? t : min(span.a, t)
            span.b = max(span.b, t)
            days[day] = span
            let type = str(j[kType])
            if isUser {
                // 带工具结果的是工具输出，不是人打的字，不用解析内容
                guard type == "user", !EchoLines.has(b, needleToolResult),
                      let d = try? JSONSerialization.jsonObject(with: Data(buffer: b)) as? [String: Any],
                      EchoExport.userRole(d)?.role == "user" else { return }
                days[day, default: .init()].m += 1
            } else if isQueued {
                guard let d = try? JSONSerialization.jsonObject(with: Data(buffer: b)) as? [String: Any], EchoExport.queuedPrompt(d) != nil else { return }
                days[day, default: .init()].m += 1
            } else if isUsage {
                guard type == "assistant" else { return }
                usage(j, day)
            } else {
                guard str(j[kSubtype]) == "turn_duration" else { return }
                let ms = num(j[kDuration])
                var s = days[day, default: .init()]
                s.ms += ms
                s.lg = max(s.lg, ms)
                days[day] = s
            }
        }
        for f in from > 0 ? [] : subagentFiles(url) {
            try EchoLines.each(f) { line in
                let b = EchoLines.trim(line)
                guard !EchoLines.has(b, needleUser), EchoLines.has(b, needleAsst), EchoLines.has(b, needleUsage), let j = RawJSON.parse(b),
                      str(j[kType]) == "assistant", let ts = str(j[kTs]), let t = epoch(ts) else { return }
                usage(j, localDay(t, &offsets))
            }
        }
        return (days, seen.union(uids))
    }

    /// Codex 的会话按天汇总：我的消息数人打的字（EchoExport.codexUserParts）；Token 取 token_usage_record（按 response_id 去重，
    /// 模型取最近一条 turn_context）：缓存读取含在输入里，思考含在输出里，所以 [输入 − 读缓存, 输出, 读缓存, 0, 0]；
    /// AI 干活取 task_complete 的 duration_ms
    static func readCodex(_ url: URL, skip: Set<String> = []) throws -> (days: [String: EchoDayStat], ids: Set<String>) {
        var days: [String: EchoDayStat] = [:], seen = Set<String>(), offsets: [Int: Int] = [:], model = "?"
        let wanted = ["\"type\":\"turn_context\"", "\"type\":\"token_usage_record\"", "\"task_complete\"", "\"role\":\"user\""].map { Array($0.utf8) }
        func touch(_ ts: String?) -> String? {
            guard let ts, let t = epoch(ts) else { return nil }
            let day = localDay(t, &offsets)
            var s = days[day, default: .init()]
            s.a = s.a == 0 ? t : min(s.a, t)
            s.b = max(s.b, t)
            days[day] = s
            return day
        }
        try EchoLines.each(url) { line in
            let b = EchoLines.trim(line)
            guard wanted.contains(where: { EchoLines.has(b, $0) }),
                  let d = (try? JSONSerialization.jsonObject(with: Data(buffer: b))) as? [String: Any], let p = d["payload"] as? [String: Any] else { return }
            let t = d["type"] as? String, pt = p["type"] as? String, ts = d["timestamp"] as? String
            switch (t, pt) {
            case ("turn_context", _):
                if let m = p["model"] as? String, !m.isEmpty { model = m }
            case ("token_usage_record", _):
                guard let u = p["usage"] as? [String: Any] else { return }
                let rid = p["response_id"] as? String ?? UUID().uuidString
                guard seen.insert(rid).inserted, !skip.contains(rid), let day = touch(ts) else { return }
                func n(_ k: String) -> Double { (u[k] as? NSNumber)?.doubleValue ?? 0 }
                let cached = n("cached_input_tokens")
                let add = [max(0, n("input_tokens") - cached), n("output_tokens"), cached, 0, 0]
                days[day]!.k[model] = zip(days[day]!.k[model] ?? [0, 0, 0, 0, 0], add).map { $0 + $1 }
            case ("event_msg", "task_complete"):
                guard let ms = (p["duration_ms"] as? NSNumber)?.doubleValue, let day = touch(ts) else { return }
                days[day]!.ms += ms
                days[day]!.lg = max(days[day]!.lg, ms)
            case ("response_item", "message") where p["role"] as? String == "user":
                guard !EchoExport.codexUserParts(p).human.isEmpty, let day = touch(ts) else { return }
                days[day]!.m += 1
            default: break
            }
        }
        return (days, seen)
    }

    /// 会话归到哪个项目：和左栏目录树同一套路径，取大目录下面那一级（~/Desktop/项目代码/NAS/伙伴云NAS应用 → NAS）；
    /// 以「.」开头的目录（.worktrees）算进上一级。仓库根比这一级浅时取仓库根（~/code/NAS/伙伴云NAS应用 → NAS）；
    /// 另一台电脑上的路径（/Users/别的名字/…）按本机的家目录看，两台电脑的同一个项目归到一起
    static func project(_ path: String) -> String {
        if let a = EchoPath.alias[EchoPath.real(path)] { return a }
        let (home, comps) = EchoPath.parts(localized(path))
        if home, let i = shallowRepo(comps) { return comps[i] }
        return comps.count >= 3 ? comps[2] : comps.last ?? "~"
    }

    /// 总览卡片上写的路径：大目录加项目（~/Desktop/项目代码/NAS/伙伴云NAS应用 → 项目代码/NAS，~/code/NAS/伙伴云NAS应用 → code/NAS）
    static func projectPath(_ path: String) -> String {
        if let a = EchoPath.alias[EchoPath.real(path)] { return a }
        let (home, comps) = EchoPath.parts(localized(path))
        if home, let i = shallowRepo(comps) { return i == 0 ? comps[0] : comps[i - 1] + "/" + comps[i] }
        return comps.count >= 3 ? comps[1] + "/" + comps[2] : comps.last ?? "~"
    }

    /// 另一台电脑的家目录换成本机的：/Users/别的名字/code/NAS → ~/code/NAS
    static func localized(_ path: String) -> String {
        let home = NSHomeDirectory()
        guard path.hasPrefix("/Users/"), path != home, !path.hasPrefix(home + "/") else { return path }
        let c = path.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: true)
        return c.count == 3 ? home + "/" + c[2] : home
    }

    nonisolated(unsafe) private static var repoCache: [String: Int] = [:]   // -1：前两级里没有仓库根
    private static let repoLock = NSLock()

    /// 家目录下前两级里有没有仓库根（带 .git），有的话在第几级（comps 是家目录下面的各级）；层数不够时没有
    private static func shallowRepo(_ comps: [String]) -> Int? {
        guard comps.count >= 2 else { return nil }
        let key = comps.prefix(2).joined(separator: "/")
        repoLock.lock(); let hit = repoCache[key]; repoLock.unlock()
        if let hit { return hit < 0 ? nil : hit }
        let fm = FileManager.default, home = NSHomeDirectory()
        var found = -1
        for i in 0..<2 where fm.fileExists(atPath: home + "/" + comps.prefix(i + 1).joined(separator: "/") + "/.git") { found = i; break }
        repoLock.lock(); repoCache[key] = found; repoLock.unlock()
        return found < 0 ? nil : found
    }

    // MARK: Git

    struct Commit: Codable { var h: String; var p: String; var d: String; var s: String; var a: Int; var r: Int; var f: [String] }

    /// 跑一条 git 命令（只读），出错返回空
    static func git(_ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : ""
    }

    /// 会话目录对应的仓库目录：分支工作区合完删掉了，换成它所在的主目录（…/回响/.worktrees/整理 → …/回响）
    static func liveDir(_ cwd: String) -> String? {
        let fm = FileManager.default
        if fm.fileExists(atPath: cwd) { return cwd }
        if let r = cwd.range(of: "/.worktrees/") {
            let main = String(cwd[..<r.lowerBound])
            if fm.fileExists(atPath: main) { return main }
        }
        return nil
    }

    /// 目录本身不在仓库里（在「项目代码」这种上级目录开的会话）：往下找两层里的仓库，以「.」开头的目录不进。家目录和根目录不找
    static func reposBelow(_ dir: String) -> [String] {
        let fm = FileManager.default
        guard dir != NSHomeDirectory(), dir != "/" else { return [] }
        func kids(_ d: String) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: d)) ?? []).filter { !$0.hasPrefix(".") }.map { d + "/" + $0 }
                .filter { var isDir: ObjCBool = false; return fm.fileExists(atPath: $0, isDirectory: &isDir) && isDir.boolValue }
        }
        let isRepo = { (d: String) in fm.fileExists(atPath: d + "/.git") }
        var out: [String] = []
        for k in kids(dir) {
            if isRepo(k) { out.append(k); continue }
            out += kids(k).filter(isRepo)
        }
        return out
    }

    /// 会话所在目录里的 Git 仓库，从 since 起的提交（不含合并提交）；同一个提交在几个工作区只算一次。
    /// 会话目录不在仓库里时，算它下面两层里的仓库（规则见 设计/总览/说明.md「数怎么算」）。
    /// 改到的文件写成「仓库第一次提交的前 12 位/相对路径」，和各台电脑的提交记录（EchoGitLog）一个写法，同一个文件只算一次；
    /// roots：本机仓库第一次提交 → 仓库目录，记录里的提交归到本机这个仓库的项目
    static func commits(cwds: Set<String>, since: String) -> (list: [Commit], roots: [String: String]) {
        // 几十个目录、十几个仓库，一个个跑要几秒：并行跑
        let dirs = Set(cwds.compactMap(liveDir)).sorted()
        var tops = [[String]](repeating: [], count: dirs.count)
        tops.withUnsafeMutableBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: dirs.count) { i in
                let top = git(["-C", dirs[i], "rev-parse", "--show-toplevel"]).trimmingCharacters(in: .whitespacesAndNewlines)
                buf[i] = top.isEmpty ? reposBelow(dirs[i]) : [top]
            }
        }
        let repos = Set(tops.joined()).sorted()
        // --since 只写日期时 git 会配上现在的钟点（下午 3 点跑就从那天下午 3 点算起），那天早些时候的提交会漏：写明从 0 点起
        // git log --numstat 在大仓库上要好几秒：每个仓库先用 rev-parse --all（很快）取各分支指向的提交当指纹，
        // 指纹和起始日期都没变就用上次的结果，只重跑变了的仓库
        let cacheURL = EchoLibrary.supportDir.appendingPathComponent("总览git缓存.json")
        let cache = (try? Data(contentsOf: cacheURL)).flatMap { try? JSONDecoder().decode([String: GitLogCache].self, from: $0) } ?? [:]
        var got = [GitLogCache?](repeating: nil, count: repos.count)
        got.withUnsafeMutableBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: repos.count) { i in
                let key = since + "\n" + git(["-C", repos[i], "rev-parse", "--all"])
                if let c = cache[repos[i]], c.key == key, c.root != nil { buf[i] = c; return }
                buf[i] = GitLogCache(key: key, log: EchoGitLog.log(repos[i], since: since), root: EchoGitLog.root(repos[i]) ?? "")
            }
        }
        var fresh: [String: GitLogCache] = [:]
        for (i, r) in repos.enumerated() { fresh[r] = got[i] }
        if let d = try? JSONEncoder().encode(fresh) { try? d.write(to: cacheURL, options: .atomic) }
        var seen = Set<String>(), out: [Commit] = [], roots: [String: String] = [:]
        for (r, g) in zip(repos, got) {
            guard let g else { continue }
            let root = g.root ?? ""
            if !root.isEmpty, roots[root] == nil { roots[root] = r }
            let base = root.isEmpty ? r : String(root.prefix(12))
            for c in EchoGitLog.parse(g.log) where seen.insert(c.h).inserted {
                out.append(Commit(h: c.h, p: project(r), d: c.d, s: c.s, a: c.a, r: c.r, f: c.f.map { base + "/" + $0 }))
            }
        }
        return (out, roots)
    }

    /// 本机仓库里的提交，加上各台电脑的提交记录里本机仓库没有的（另一台电脑上提交、本机没拉取的，只在另一台电脑上的仓库，挪走、删掉了的仓库），按提交号去重。
    /// 记录里的仓库本机也有时项目按本机的仓库取，没有时按记录里的路径换成本机的项目（project）
    static func merged(_ local: [Commit], roots: [String: String], records: [(computer: String, record: EchoGitLog.Record)], since: String) -> [Commit] {
        var seen = Set(local.map(\.h)), out = local
        for (_, rec) in records.sorted(by: { ($0.computer, $0.record.root) < ($1.computer, $1.record.root) }) {
            let p = roots[rec.root].map(project) ?? project(rec.path), base = String(rec.root.prefix(12))
            for c in rec.commits where String(c.d.prefix(10)) >= since && seen.insert(c.h).inserted {
                out.append(Commit(h: c.h, p: p, d: c.d, s: c.s, a: c.a, r: c.r, f: c.f.map { base + "/" + $0 }))
            }
        }
        return out
    }

    // MARK: 汇总

    /// 整理成 overview.js 要的 JSON。同步执行，放在后台线程调用
    static func build(_ sessions: [EchoSession], deleted: [EchoDeletedSession] = []) -> Data {
        build(sessions, deleted: deleted, skipCloud: false).data
    }

    /// skipCloud：会话文件或它的子代理记录只在 iCloud 云端、缓存里又没有的，这次不算，记进 waiting 并叫 iCloud 下载（应用里用，见 EchoCloud）
    static func build(_ sessions: [EchoSession], deleted: [EchoDeletedSession] = [], skipCloud: Bool) -> (data: Data, waiting: [String]) {
        let cache = EchoStatsCache(entries: EchoCache.load("总览", as: EchoStatsCache.Entry.self))
        var fresh = EchoStatsCache()
        var list: [[String: Any]] = []
        // 缓存里没有、或文件变了的，并发读（第一次打开时一百多个文件，一个个读要十几秒）
        let stamps = sessions.map { stamp($0.url) }
        var read = [(days: [String: EchoDayStat], ids: Set<String>)?](repeating: nil, count: sessions.count)
        var todo = sessions.indices.filter { i in stamps[i] != nil && cache.entries[sessions[i].url.path]?.stamp != stamps[i] }
        var waiting: [String] = [], held = Set<Int>()   // held：在等 iCloud 下载的会话
        if skipCloud {
            todo = todo.filter { i in
                let cloud = ([sessions[i].url] + subagentFiles(sessions[i].url)).map(\.path).filter(EchoCloud.isPlaceholder)
                waiting += cloud
                if !cloud.isEmpty { held.insert(i) }
                return cloud.isEmpty
            }
            EchoCloud.download(waiting)
        }
        var marks = [(off: Int64, sig: String, sub: EchoFileStamp)?](repeating: nil, count: sessions.count)
        read.withUnsafeMutableBufferPointer { buf in
            marks.withUnsafeMutableBufferPointer { mb in
                DispatchQueue.concurrentPerform(iterations: todo.count) { n in
                    let i = todo[n], url = sessions[i].url
                    // Claude 的会话：记下读到哪、那一段的校验；备份只在末尾接了新行（开头一段和那时一样）、子代理没变，就只读新接的行
                    guard !((try? EchoExport.isCodexFile(url)) ?? true), let size = fileStamp(url)?.size, let sig = EchoIndex.signature(url, upTo: Int(size)) else {
                        buf[i] = try? self.readAll(url); return
                    }
                    let sub = subStamp(url)
                    if let e = cache.entries[url.path], let off = e.off, off > 0, off < size, e.sub == sub, let old = e.sig,
                       EchoIndex.signature(url, upTo: Int(off)) == old {
                        buf[i] = try? self.readAll(url, from: UInt64(off), days: e.days, seen: Set(e.r ?? []))
                    } else {
                        buf[i] = try? self.readAll(url)
                    }
                    if buf[i] != nil { mb[i] = (size, sig, sub) }
                }
            }
        }
        var entries = [EchoStatsCache.Entry?](repeating: nil, count: sessions.count)
        for (i, s) in sessions.enumerated() {
            guard let stamp = stamps[i] else { continue }
            if let e = cache.entries[s.url.path], e.stamp == stamp { entries[i] = e }
            else if let d = read[i] {
                entries[i] = .init(stamp: stamp, days: d.days, r: d.ids.isEmpty ? nil : d.ids.sorted(), off: marks[i]?.off, sig: marks[i]?.sig, sub: marks[i]?.sub)
            }
            else if held.contains(i), let e = cache.entries[s.url.path] { entries[i] = e }   // 等 iCloud 下载的：先算上次的，记录不换，下完再读
            if let e = entries[i] { fresh.entries[s.url.path] = e }
        }
        // 同一次请求、同一条消息出现在几个会话里（复制、分叉出来的会话带着原会话的记录，同一个会话在两台电脑上分叉）：
        // 算给最早开始的那个，其余的去掉这些重读
        var counted = Set<String>()
        var days = [[String: EchoDayStat]?](repeating: nil, count: sessions.count)
        for i in sessions.indices.sorted(by: { (sessions[$0].meta.start, sessions[$0].url.path) < (sessions[$1].meta.start, sessions[$1].url.path) }) {
            guard let e = entries[i] else { continue }
            let ids = Set(e.r ?? [])
            let dup = ids.intersection(counted)
            counted.formUnion(ids)
            if dup.isEmpty { days[i] = e.days; continue }
            let key = String(EchoHash.fnv(dup.sorted().joined(separator: "\n").utf8), radix: 36) + "/\(dup.count)"
            if e.dk == key, let dd = e.dd { days[i] = dd; continue }
            let cloud = skipCloud && ([sessions[i].url] + subagentFiles(sessions[i].url)).contains { EchoCloud.isPlaceholder($0.path) }
            guard !cloud, let dd = try? readAll(sessions[i].url, skip: dup).days else { days[i] = e.days; continue }
            days[i] = dd
            fresh.entries[sessions[i].url.path]?.dk = key
            fresh.entries[sessions[i].url.path]?.dd = dd
        }
        // 会话里做的提交从索引取（EchoIndex.commits），提交归会话用它；索引还没建好时是空的，提交只按时间归
        let made = EchoIndex.sessionCommits()
        for (i, s) in sessions.enumerated() {
            guard entries[i] != nil, let days = days[i], !days.isEmpty else { continue }
            let g = EchoIndex.commitKeys(made[s.id] ?? [])
            let dict = days.mapValues { d -> [String: Any] in ["m": d.m, "ms": d.ms, "lg": d.lg, "k": d.k, "a": d.a, "b": d.b] }
            var one: [String: Any] = ["id": s.id, "t": s.displayTitle, "w": s.projectPath,
                                      "p": project(s.projectPath), "d": projectPath(s.projectPath), "c": s.computer, "days": dict]
            if !g.isEmpty { one["g"] = g }
            if s.app != .claude { one["a"] = s.app.rawValue }
            one["z"] = s.size   // 备份文件多大：备份页的「备份趋势」按会话开始那周累加
            list.append(one)
        }
        EchoCache.save("总览", fresh.entries)
        // 删掉的会话照算；从废纸篓放回来的（同一台电脑、同一个会话 ID 又读到了）用读到的，不算两遍
        let live = Set(sessions.map { $0.computer + "/" + $0.sessionId })
        let gone = deleted.filter { !live.contains($0.c + "/" + $0.sid) && !$0.days.isEmpty }
        for g in gone {
            let dict = g.days.mapValues { d -> [String: Any] in ["m": d.m, "ms": d.ms, "lg": d.lg, "k": d.k, "a": d.a, "b": d.b] }
            var one: [String: Any] = ["id": "deleted:" + g.c + "/" + g.sid, "x": 1, "t": g.t, "w": g.cwd, "p": project(g.cwd), "d": projectPath(g.cwd), "c": g.c, "days": dict]
            if let h = g.g, !h.isEmpty { one["g"] = h }
            list.append(one)
        }

        // Git：本机会话的目录现读，加上各台电脑的提交记录；从最早有会话的那天起，最多半年
        let first = list.flatMap { ($0["days"] as? [String: Any])?.keys.map { $0 } ?? [] }.min() ?? ""
        let half = Calendar.current.date(byAdding: .month, value: -6, to: Date())!
        let since = max(first, String(EchoTime.formatted(half, "yyyy-MM-dd")))
        let cwds = Set(sessions.filter { $0.computer == EchoPrefs.computerName }.map(\.meta.cwd).filter { !$0.isEmpty }
                       + gone.filter { $0.c == EchoPrefs.computerName }.map(\.cwd))
        var commits: [Commit] = []
        if !first.isEmpty {
            let local = self.commits(cwds: cwds, since: since)
            let recs = EchoGitLog.loadAll(EchoPrefs.backupRoot, skipCloud: skipCloud)
            waiting += recs.waiting
            commits = merged(local.list, roots: local.roots, records: recs.records, since: since)
        }
        let owners = owner(commits, list)
        let gitList = commits.enumerated().map { i, c -> [String: Any] in
            var x: [String: Any] = ["h": c.h, "p": c.p, "d": c.d, "s": c.s, "a": c.a, "r": c.r, "f": c.f]
            if let o = owners[i] { x["o"] = o }
            return x
        }

        let out: [String: Any] = ["today": EchoTime.formatted(Date(), "yyyy-MM-dd"), "sessions": list, "commits": gitList, "backup": backupSummary(sessions)]
        let data = (try? JSONSerialization.data(withJSONObject: out)) ?? Data("{}".utf8)
        try? data.write(to: lastURL, options: .atomic)
        return (data, waiting)
    }

    nonisolated(unsafe) private static var repoProjects: [String: String] = [:]

    /// 提交时所在的文件夹 → 项目名，和本机仓库里的提交同一套（project）：分支工作区算主目录的；
    /// 本机有这个文件夹时往上找到仓库根再取，没有时（另一台电脑上的）直接按路径取
    static func repoProject(_ dir: String) -> String {
        repoLock.lock(); let hit = repoProjects[dir]; repoLock.unlock()
        if let hit { return hit }
        var d = localized(dir)
        if let r = d.range(of: "/.worktrees/") { d = String(d[..<r.lowerBound]) }
        let fm = FileManager.default, home = NSHomeDirectory()
        var cur = d
        while cur.count > 1, cur != home {
            if fm.fileExists(atPath: cur + "/.git") { d = cur; break }
            cur = (cur as NSString).deletingLastPathComponent
        }
        let name = project(d)
        repoLock.lock(); repoProjects[dir] = name; repoLock.unlock()
        return name
    }

    /// 提交归到哪个会话（总览和 ech 用同一个结果）：先看哪个会话里做了这次提交（会话的 g，从索引里这个会话做的提交来：提交号前 7 位，
    /// 和「m:」加说明第一行前 30 字），在别的文件夹里提交的也对得上；没有的，同一项目、提交时间落在会话这天的起止之间
    /// （前后各放宽 10 分钟），几个都对得上取这天 Token 多的；都对不上的不归任何会话，只算进当天的提交次数
    static func owner(_ commits: [Commit], _ sessions: [[String: Any]]) -> [String?] {
        var byKey: [String: String] = [:]
        var byProject: [String: [[String: Any]]] = [:]   // 几千次提交逐个对几百个会话：先按项目分好
        // 复制、分叉出来的会话带着原会话的提交：归最早开始的那个（和算 Token 一样）
        func began(_ s: [String: Any]) -> Double { (s["days"] as? [String: [String: Any]] ?? [:]).values.compactMap { $0["a"] as? Double }.min() ?? 0 }
        for s in sessions.sorted(by: { (began($0), $0["id"] as? String ?? "") < (began($1), $1["id"] as? String ?? "") }) {
            for h in s["g"] as? [String] ?? [] where byKey[h.hasPrefix("m:") ? h : String(h.prefix(7))] == nil { byKey[h.hasPrefix("m:") ? h : String(h.prefix(7))] = s["id"] as? String }
            byProject[s["p"] as? String ?? "", default: []].append(s)
        }
        var offsets: [Int: Int] = [:]
        return commits.map { c in
            if let o = byKey[String(c.h.prefix(7))] ?? byKey["m:" + commitKey(c.s)] { return o }
            guard let t = EchoTime.parse(c.d)?.timeIntervalSince1970 else { return nil }
            let day = localDay(t, &offsets)
            var best: (String, Double)?
            for s in byProject[c.p] ?? [] {
                guard let d = (s["days"] as? [String: [String: Any]])?[day], let a = d["a"] as? Double, let b = d["b"] as? Double,
                      t >= a - 600, t <= b + 600 else { continue }
                let tok = (d["k"] as? [String: [Double]] ?? [:]).values.reduce(0) { $0 + $1.reduce(0, +) }
                if best == nil || tok > best!.1 { best = (s["id"] as? String ?? "", tok) }
            }
            return best?.0
        }
    }

    /// 总览「备份」页的数：这台电脑各应用备份了几个会话、原会话多大（备份记录里记的大小）、备份多大（备份文件夹里的文件）、
    /// 几个会话的原文件已经不在了（Claude 清理、自动清理后只在备份里），加上上次备份时间和备份日志
    static func backupSummary(_ sessions: [EchoSession]) -> [String: Any] {
        let fm = FileManager.default, comp = EchoPrefs.computerDir, me = EchoPrefs.computerName
        var apps: [[String: Any]] = []
        let dirs: [(EchoSource, URL, URL)] = [(.claude, EchoPrefs.claudeDir, EchoBackup.source),
                                              (.codex, EchoPrefs.codexDir, EchoBackup.codexSource)]
        for (src, dir, origin) in dirs {
            let rec = EchoBackupRecord.load(dir.appendingPathComponent("备份记录.json"))
            guard !rec.files.isEmpty else { continue }
            let srcBytes = rec.files.values.reduce(Int64(0)) { $0 + $1.size }
            var bak: Int64 = 0
            for case let u as URL in fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: .skipsHiddenFiles)?.allObjects ?? [] {
                if let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true { bak += Int64(v.fileSize ?? 0) }
            }
            // 原文件不在了的会话：Claude 看 <项目目录>/<会话>.jsonl；Codex 同一个会话可能在 sessions 和 archived_sessions 都记过，按文件名算
            var gone = 0
            switch src {
            case .claude:
                gone = rec.files.keys.filter { $0.hasSuffix(".jsonl") && $0.split(separator: "/").count == 2 && !fm.fileExists(atPath: origin.appendingPathComponent($0).path) }.count
            case .codex:
                var alive: [String: Bool] = [:]
                for k in rec.files.keys where k.contains("rollout-") {
                    let name = (k as NSString).lastPathComponent.replacingOccurrences(of: ".zst", with: "")
                    alive[name] = (alive[name] ?? false) || fm.fileExists(atPath: origin.appendingPathComponent(k).path)
                }
                gone = alive.values.filter { !$0 }.count
            }
            apps.append(["app": src.rawValue, "sessions": sessions.filter { $0.computer == me && $0.app == src }.count,
                         "src": srcBytes, "bak": bak, "gone": gone])
        }
        // 备份里各类内容各占多少（要把备份读一遍，几秒；总览在后台整理）
        let b = EchoStorage.backup(comp)
        let kinds = EchoStorage.Kind.allCases.map { ["k": $0.rawValue, "b": b.bytes[$0] ?? 0] as [String: Any] }
        var out: [String: Any] = ["apps": apps, "log": EchoBackupLog.load(comp), "kinds": kinds]
        if let d = EchoPrefs.lastSuccess { out["last"] = ISO8601DateFormatter().string(from: d) }
        return out
    }

    /// 上次整理好的总览：应用打开时先显示它，后台整理完再换
    private static var lastURL: URL { EchoLibrary.supportDir.appendingPathComponent("总览数据.json") }
    static func loadLast() -> Data? { try? Data(contentsOf: lastURL) }
    /// 总览数据是什么时候生成的
    static var lastUpdated: Date? { (try? FileManager.default.attributesOfItem(atPath: lastURL.path))?[.modificationDate] as? Date }
}
