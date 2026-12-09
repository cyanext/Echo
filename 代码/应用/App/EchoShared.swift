// 共享索引（需求 文档/需求文档/版本需求/v0.20.0-共享索引.md）：本机原记录（Claude Code、Antigravity）里的对话，回响和别的应用共用一份，
// 放在 ~/Library/Application Support/cyanext/会话索引.sqlite。两边按同一份规则各自写，谁先看到新内容谁接上：每句写入前在事务里再看一眼
// 这个会话已读到哪，别人先接过了就不写。只收对话文字，不收工具调用、工具输出、命令输出；原记录只读。
// 规则改了加 rules，表结构不兼容地改了换文件名（见需求「六、兼容」）。样本和预期在 tests/fixtures/共享索引/，另一边的测试也跑它
import Foundation
import CryptoKit

enum EchoShared {
    static let schema = "1"
    /// 解析规则的版本：下面 parse 的任何一条改了就加一，旧规则读的会话整个重读（2：新增 Antigravity {"step_index": 行与 /rewind 重建）
    static let rules = 2

    static var url: URL {
        #if TEST
        EchoLibrary.supportDir.appendingPathComponent("cyanext/会话索引.sqlite")
        #else
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("cyanext/会话索引.sqlite")
        #endif
    }

    /// 原记录的根目录。测试里不碰本机的 ~/.claude：用 ECHO_TEST_PROJECTS，没设时是缓存目录里一个空文件夹
    static var root: URL {
        #if TEST
        ProcessInfo.processInfo.environment["ECHO_TEST_PROJECTS"].map { URL(fileURLWithPath: $0) } ?? EchoLibrary.supportDir.appendingPathComponent("空的projects")
        #else
        EchoSource.claude.origin
        #endif
    }

    /// Antigravity 原记录的根目录列表（CLI 优先，桌面版次之）。测试里不碰本机 ~/.gemini
    static var antigravityRoots: [URL] {
        #if TEST
        if let env = ProcessInfo.processInfo.environment["ECHO_TEST_AGY_BRAINS"], !env.isEmpty {
            return env.split(separator: ":").map { URL(fileURLWithPath: String($0)) }
        }
        return []
        #else
        return EchoAntigravityProvider.allOrigins.map { $0.appendingPathComponent("brain") }
        #endif
    }

    // MARK: 开库

    /// 开库，没有就建（文件夹 0700、文件 0600）。writable：表结构认得、root 和这份索引对得上，才能写；
    /// 表结构比自己新（不认得）时返回 nil，当没有这个库
    static func open(root: URL = root, readonly: Bool = false) throws -> (db: EchoDB, writable: Bool)? {
        let fm = FileManager.default
        if readonly {
            guard fm.fileExists(atPath: url.path) else { return nil }
            let db = try EchoDB(url, readonly: true)
            var v = ""
            try? db.rows("SELECT v FROM meta WHERE k='schema'") { v = $0.text(0) }
            return v == schema ? (db, false) : nil
        }
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let db = try EchoDB(url)
        chmod(url.path, 0o600)
        try db.exec("PRAGMA busy_timeout=5000")
        try db.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;")
        try db.exec("BEGIN IMMEDIATE")
        do {
            try db.exec("CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT)")
            var meta: [String: String] = [:]
            try db.rows("SELECT k, v FROM meta") { meta[$0.text(0)] = $0.text(1) }
            if meta["schema"] == nil {
                try db.exec("""
                CREATE TABLE IF NOT EXISTS src(id INTEGER PRIMARY KEY, sid TEXT UNIQUE, path TEXT, size INTEGER, done INTEGER, lines INTEGER,
                                               head TEXT, rules INTEGER, updated REAL, writer TEXT);
                CREATE TABLE IF NOT EXISTS talk(id INTEGER PRIMARY KEY, src INTEGER, off INTEGER, line INTEGER, ts TEXT, kind TEXT,
                                                peer TEXT, agent TEXT, uuid TEXT, text TEXT);
                CREATE INDEX IF NOT EXISTS talk_src ON talk(src, off);
                CREATE VIRTUAL TABLE IF NOT EXISTS talk_fts USING fts5(text, content='talk', content_rowid='id', tokenize='trigram');
                CREATE TRIGGER IF NOT EXISTS talk_ai AFTER INSERT ON talk BEGIN INSERT INTO talk_fts(rowid, text) VALUES (new.id, new.text); END;
                CREATE TRIGGER IF NOT EXISTS talk_ad AFTER DELETE ON talk BEGIN INSERT INTO talk_fts(talk_fts, rowid, text) VALUES('delete', old.id, old.text); END;
                """)
                try db.prepare("INSERT INTO meta VALUES('schema', ?), ('root', ?)").run([schema, root.standardizedFileURL.path])
                meta["schema"] = schema; meta["root"] = root.standardizedFileURL.path
            }
            try db.exec("COMMIT")
            guard meta["schema"] == schema else { return nil }
            return (db, meta["root"] == root.standardizedFileURL.path)
        } catch {
            try? db.exec("ROLLBACK")
            throw error
        }
    }

    // MARK: 规则

    struct Row: Equatable { var off: Int; var line: Int; var ts: String; var kind: String; var peer: String?; var agent: String?; var uuid: String; var text: String }

    private static let drop = try! NSRegularExpression(pattern: #"<system-reminder>[\s\S]*?</system-reminder>|<local-command-caveat>[\s\S]*?</local-command-caveat>|<command-message>[\s\S]*?</command-message>"#)
    private static let pasted = try! NSRegularExpression(pattern: #"<pasted_content id="[^"]*">\n?([\s\S]*?)\n?</pasted_content id="[^"]*">"#)
    private static let cross = try! NSRegularExpression(pattern: #"^<cross-session-message\b[^>]*?from-name="([^"]*)"[^>]*>\n?([\s\S]*?)\n?</cross-session-message>\s*$"#)
    /// 命令输出、系统注入、中断提示：不收
    private static let skipPrefixes = ["<local-command-stdout>", "<local-command-stderr>", "<bash-stdout>", "<bash-stderr>",
                                       "<user-prompt-submit-hook>", "[Image:", "Caveat:", "[Request interrupted"]

    private static func replace(_ re: NSRegularExpression, _ s: String, _ with: String) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with)
    }

    private static func tag(_ text: String, _ name: String) -> String? {
        guard let r = text.range(of: "<\(name)>"), let e = text.range(of: "</\(name)>", range: r.upperBound..<text.endIndex) else { return nil }
        return String(text[r.upperBound..<e.lowerBound]).trimmed
    }

    /// 人那边的一段文字：去掉系统加的标记和粘贴标记，再分出斜杠命令、终端命令、后台任务唤醒、人说的话
    static func human(_ raw: String) -> (kind: String, text: String)? {
        let text = replace(pasted, replace(drop, raw, ""), "$1").trimmed
        if text.isEmpty { return nil }
        if let c = tag(text, "command-name"), !c.isEmpty { return ("command", (c + " " + (tag(text, "command-args") ?? "")).trimmed) }
        if let b = tag(text, "bash-input"), !b.isEmpty { return ("command", "! " + b) }
        if text.hasPrefix("<task-notification>") { return ("wake", tag(text, "summary").flatMap { $0.isEmpty ? nil : $0 } ?? "后台任务已完成") }
        if skipPrefixes.contains(where: text.hasPrefix) { return nil }
        return ("user", text)
    }

    /// 子代理交回的报告：origin.from 是子代理编号，body 是给 Claude 看的说明接上每行缩进两格的报告；不是这个样子的不收
    static func handBack(_ from: String, _ body: String) -> String? {
        guard !from.isEmpty, body.hasPrefix("[Subagent hand-back]"), let r = body.range(of: "The report follows:\n") else { return nil }
        let s = body[r.upperBound...].split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasPrefix("  ") ? String($0.dropFirst(2)) : String($0) }.joined(separator: "\n").trimmed
        return s.isEmpty ? nil : s
    }

    private static func texts(_ content: Any?) -> [String] {
        if let s = content as? String { return [s] }
        return (content as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.map { $0["text"] as? String ?? "" }
    }

    /// 一行记录收成什么（规则见需求「三、规则」），nil 是不收；同时支持 Claude Code 与 Antigravity（含 step_index）
    static func parse(_ d: [String: Any]) -> (kind: String, peer: String?, agent: String?, text: String)? {
        if d["step_index"] != nil {
            let t = d["type"] as? String ?? ""
            switch t {
            case "USER_INPUT":
                let text = EchoAntigravity.extractUserRequest(d["content"] as? String ?? "")
                return text.isEmpty ? nil : ("user", nil, nil, text)
            case "PLANNER_RESPONSE":
                let text = (d["content"] as? String ?? "").trimmed
                return text.isEmpty ? nil : ("reply", nil, nil, text)
            case "CHECKPOINT":
                let text = (d["content"] as? String ?? "").trimmed
                return text.isEmpty ? nil : ("summary", nil, nil, text)
            case "SYSTEM_MESSAGE":
                guard let sub = EchoAntigravity.parseSubagentMessage(d["content"] as? String ?? "") else { return nil }
                return ("peer", nil, sub.sender, sub.body)
            default:
                return nil
            }
        }
        let t = d["type"] as? String
        let yes = EchoExport.truthy
        if yes(d["isSidechain"]) { return nil }
        let message = d["message"] as? [String: Any]
        if t == "user", yes(d["isCompactSummary"]) {
            let s = texts(message?["content"]).joined(separator: "\n").trimmed
            return s.isEmpty ? nil : ("summary", nil, nil, s)
        }
        if yes(d["isVisibleInTranscriptOnly"]) { return nil }
        switch t {
        case "user":
            if let o = d["origin"] as? [String: Any], o["kind"] as? String == "peer" {
                let name = o["name"] as? String ?? "", body = (o["body"] as? String ?? "").trimmed
                if !name.isEmpty, !body.isEmpty { return ("peer", name, nil, body) }
                if let from = o["from"] as? String, let r = handBack(from, o["body"] as? String ?? "") { return ("peer", nil, from, r) }
                return nil
            }
            if yes(d["isMeta"]) { return nil }
            if let list = message?["content"] as? [[String: Any]], list.contains(where: { $0["type"] as? String == "tool_result" }) { return nil }
            guard let h = human(texts(message?["content"]).joined(separator: "\n")) else { return nil }
            return (h.kind, nil, nil, h.text)
        case "attachment":
            guard let a = d["attachment"] as? [String: Any], a["type"] as? String == "queued_command", let o = a["origin"] as? [String: Any] else { return nil }
            if o["kind"] as? String == "peer" {
                if let p = (a["prompt"] as? String)?.trimmed, let m = cross.firstMatch(in: p, range: NSRange(p.startIndex..., in: p)),
                   let n = Range(m.range(at: 1), in: p), let b = Range(m.range(at: 2), in: p) {
                    let body = String(p[b]).trimmed
                    return body.isEmpty ? nil : ("peer", String(p[n]), nil, body)
                }
                if let from = o["from"] as? String, let r = handBack(from, o["body"] as? String ?? "") { return ("peer", nil, from, r) }
                return nil
            }
            guard o["kind"] as? String == "human" else { return nil }
            // prompt 是数组时只取文字块，各块照人说的规则处理，合成一条
            let parts = texts(a["prompt"]).compactMap(human)
            guard let first = parts.first else { return nil }
            return (first.kind, nil, nil, parts.map(\.text).joined(separator: "\n"))
        case "system":
            if d["subtype"] as? String == "away_summary" {
                let s = (d["content"] as? String ?? "").replacingOccurrences(of: #"\s*\(disable recaps in /config\)\s*$"#, with: "", options: .regularExpression).trimmed
                return s.isEmpty ? nil : ("recap", nil, nil, s)
            }
            if d["subtype"] as? String == "local_command", let s = d["content"] as? String, let h = human(s) { return (h.kind, nil, nil, h.text) }
            return nil
        case "assistant":
            if yes(d["isApiErrorMessage"]) { return nil }
            let s = texts(message?["content"]).joined(separator: "\n").trimmed
            return s.isEmpty ? nil : ("reply", nil, nil, s)
        default:
            return nil
        }
    }

    // 先按字节挑可能要收的行，再解析：工具结果的行、只有工具调用的回复占了记录的大半，解析它们是建索引最慢的地方
    private static let needles = ["\"type\":\"user\"", "\"type\":\"assistant\"", "\"away_summary\"", "\"queued_command\"", "\"local_command\""].map { Array($0.utf8) }
    private static let toolResult = Array("\"tool_use_id\"".utf8), toolUse = Array("\"tool_use\"".utf8), textBlock = Array("\"type\":\"text\"".utf8)
    private static let agyNeedles = ["\"type\":\"USER_INPUT\"", "\"type\":\"PLANNER_RESPONSE\"", "\"type\":\"CHECKPOINT\"", "\"type\":\"SYSTEM_MESSAGE\""].map { Array($0.utf8) }
    private static let agyGeneric = Array("\"type\":\"GENERIC\"".utf8)

    /// 从 from 字节（行首）读到最后一个完整的行。seen 是这个会话已经收过的 uuid（同一个只收第一次）
    static func read(_ file: URL, from: Int, line0: Int, seen: Set<String>) -> (rows: [Row], done: Int, lines: Int) {
        let r = readChunk(file, from: from, line0: line0, seen: seen)
        if r.rewind {
            let full = readChunk(file, from: 0, line0: 0, seen: [])
            return (full.rows, full.done, full.lines)
        }
        return (r.rows, r.done, r.lines)
    }

    private struct AgyCandidate { var off: Int; var line: Int; var step: Int; var bytes: [UInt8]? }

    /// 读取增量片段；Antigravity 检测到 /rewind（step_index 倒退或覆盖已收步骤）时返回 rewind = true 交由上层整份重读
    private static func readChunk(_ file: URL, from: Int, line0: Int, seen: Set<String>) -> (rows: [Row], done: Int, lines: Int, rewind: Bool) {
        var off = from, line = line0, done = from, out: [Row] = [], seen = seen
        var isAgy: Bool? = nil
        var agyItems: [(step: Int, item: AgyCandidate)] = []
        var rewind = false
        let maxPrevStep = from > 0 ? (seen.compactMap { $0.hasPrefix("agy:") ? Int($0.dropFirst(4)) : nil }.max() ?? -1) : -1
        var prevStep = -1

        try? EchoLines.each(file, from: UInt64(from)) { l in
            guard !rewind else { return }
            let at = off
            off += l.count
            guard l.last == 0x0A else { return }   // 写到一半的行等下一次
            line += 1; done = off
            let b = EchoLines.trim(l)
            if isAgy == nil, !b.isEmpty { isAgy = EchoAntigravity.isLine(b) }
            if isAgy == true {
                guard let step = EchoAntigravity.fastStepIndex(b) else { return }
                let isGen = EchoLines.has(b, agyGeneric)
                if from > 0 {
                    if step <= maxPrevStep || (prevStep >= 0 && step < prevStep) || (prevStep >= 0 && step == prevStep && !isGen) {
                        rewind = true
                        return
                    }
                    prevStep = step
                }
                let want = !isGen && agyNeedles.contains(where: { EchoLines.has(b, $0) })
                agyItems.append((step, AgyCandidate(off: at, line: line, step: step, bytes: want ? Array(b) : nil)))
                return
            }
            guard needles.contains(where: { EchoLines.has(b, $0) }), !EchoLines.has(b, toolResult),
                  !EchoLines.has(b, toolUse) || EchoLines.has(b, textBlock),
                  let d = try? JSONSerialization.jsonObject(with: Data(buffer: b)) as? [String: Any], let p = parse(d) else { return }
            let uuid = d["uuid"] as? String ?? ""
            if !uuid.isEmpty, !seen.insert(uuid).inserted { return }
            out.append(Row(off: at, line: line, ts: d["timestamp"] as? String ?? "", kind: p.kind, peer: p.peer, agent: p.agent, uuid: uuid, text: p.text))
        }
        if rewind { return ([], 0, 0, true) }
        if isAgy == true {
            for item in EchoAntigravity.dropRewound(agyItems) {
                guard let raw = item.bytes,
                      let d = try? JSONSerialization.jsonObject(with: Data(raw)) as? [String: Any],
                      let p = parse(d) else { continue }
                let uuid = "agy:\(item.step)"
                if !seen.insert(uuid).inserted { continue }
                out.append(Row(off: item.off, line: item.line, ts: d["created_at"] as? String ?? "", kind: p.kind, peer: p.peer, agent: p.agent, uuid: uuid, text: p.text))
            }
        }
        return (out, done, line, false)
    }

    /// 文件前 min(4096, n) 个字节的 SHA-256：认文件有没有被换成另一份
    static func head(_ file: URL, _ n: Int) -> String {
        guard let fh = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? fh.close() }
        let d = (try? fh.read(upToCount: max(0, min(4096, n)))) ?? Data()
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: 追上

    struct Result { var files = 0, changed = 0, rows = 0, removed = 0, bytes = 0; var seconds = 0.0; var skipped = false }

    private struct Known { var id: Int; var path: String; var size: Int; var done: Int; var lines: Int; var head: String; var rules: Int; var updated: Double }

    /// 会话编号要像样（8 到 64 位的十六进制和横线，两边写的一方一样）
    static func validID(_ s: String) -> Bool {
        (8...64).contains(s.count) && s.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789abcdefABCDEF-").contains($0) }
    }

    /// 原记录：<root>/<目录编码>/<会话编号>.jsonl，子代理的不算；同一个编号在两个文件夹里都有时取大的
    static func files(_ root: URL) -> [String: (url: URL, size: Int)]? {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return nil }
        var out: [String: (url: URL, size: Int)] = [:]
        for d in dirs {
            for f in (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])) ?? [] where f.pathExtension == "jsonl" {
                let sid = String(f.lastPathComponent.dropLast(6))
                guard validID(sid), let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
                let size = v.fileSize ?? 0
                if let o = out[sid], o.size >= size { continue }
                out[sid] = (f, size)
            }
        }
        return out
    }

    /// Antigravity 原记录：<brain>/<会话UUID>/.system_generated/logs/transcript_full.jsonl（跳过 subagents/*.json 登记的子代理）
    static func antigravityFiles(_ brain: URL) -> [String: (url: URL, size: Int)]? {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: brain, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) else { return nil }
        var subIDs = Set<String>()
        for d in dirs {
            let subDir = d.appendingPathComponent(".system_generated/subagents")
            for f in (try? fm.contentsOfDirectory(at: subDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] where f.pathExtension == "json" {
                subIDs.insert(f.deletingPathExtension().lastPathComponent)
            }
        }
        var out: [String: (url: URL, size: Int)] = [:]
        for d in dirs {
            let sid = d.lastPathComponent
            guard validID(sid), !subIDs.contains(sid) else { continue }
            let f = d.appendingPathComponent(".system_generated/logs/transcript_full.jsonl")
            guard let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
            out[sid] = (f, v.fileSize ?? 0)
        }
        return out
    }

    private static func normalizedPrefix(_ url: URL) -> String {
        let p = EchoPath.resolve(url.standardizedFileURL.path)
        return p.hasSuffix("/") ? p : (p + "/")
    }

    private static func normalizedPath(_ path: String) -> String {
        EchoPath.resolve((path as NSString).standardizingPath)
    }

    /// 把本机全部原记录追上：新会话从头读，变大的接上新写的行，变小、开头对不上、规则旧了、或检测到 /rewind 的整个重读，挪了文件夹的改路径；
    /// 清理失踪会话时按本次实际扫描到的来源路径前缀隔离，绝不误删其他来源（或另一侧应用写入）的记录。
    @discardableResult
    static func catchUp(root: URL = root, extraRoots: [URL]? = nil) throws -> Result {
        let t0 = Date()
        var r = Result()
        guard let (db, writable) = try open(root: root), writable else { r.skipped = true; return r }
        var listed: [String: (url: URL, size: Int)] = [:]
        var managedPrefixes: [String] = []
        if let claudeList = files(root) {
            managedPrefixes.append(normalizedPrefix(root))
            for (sid, f) in claudeList { listed[sid] = f }
        }
        for brain in (extraRoots ?? antigravityRoots) {
            guard let agyList = antigravityFiles(brain) else { continue }
            managedPrefixes.append(normalizedPrefix(brain))
            for (sid, f) in agyList where listed[sid] == nil { listed[sid] = f }
        }
        guard !managedPrefixes.isEmpty else { r.skipped = true; return r }
        var known: [String: Known] = [:]
        try db.rows("SELECT sid, id, path, size, done, lines, head, rules, updated FROM src") {
            known[$0.text(0)] = Known(id: $0.int(1), path: $0.text(2), size: $0.int(3), done: $0.int(4), lines: $0.int(5), head: $0.text(6), rules: $0.int(7), updated: $0.double(8))
        }
        r.files = listed.count
        let now = Date().timeIntervalSince1970
        // 要做的：从哪接（0 是整个重读）、原来记的（nil 是新会话）
        struct Job { var sid: String; var url: URL; var size: Int; var from: Int; var line0: Int; var old: Known? }
        var jobs: [Job] = [], moved: [(Known, String)] = []
        for (sid, f) in listed {
            guard let k = known[sid] else { jobs.append(Job(sid: sid, url: f.url, size: f.size, from: 0, line0: 0, old: nil)); continue }
            // 新规则读的会话留给新版的一方；它一天没动（新版卸掉了）才当旧的重读
            if k.rules > rules, now - k.updated < 86400 { continue }
            var rebuild = k.rules != rules
            if !rebuild, f.size == k.size {
                if f.url.path != k.path, head(f.url, k.done) == k.head { moved.append((k, f.url.path)) }
                continue
            }
            if !rebuild, f.size < k.done || head(f.url, k.done) != k.head { rebuild = true }
            if !rebuild, f.url.path != k.path { moved.append((k, f.url.path)) }
            jobs.append(Job(sid: sid, url: f.url, size: f.size, from: rebuild ? 0 : k.done, line0: rebuild ? 0 : k.lines, old: k))
        }
        // 已收过的 uuid：接上时不重复收
        var seenBy: [String: Set<String>] = [:]
        let seenQ = try db.prepare("SELECT uuid FROM talk WHERE src=? AND uuid<>''")
        for j in jobs where j.from > 0 {
            var s = Set<String>()
            try seenQ.bind([j.old!.id])
            while try seenQ.step() { s.insert(seenQ.text(0)) }
            seenBy[j.sid] = s
        }
        let read = EchoParallel.map(jobs) { j -> (rows: [Row], done: Int, lines: Int, rebuilt: Bool) in
            let chunk = Self.readChunk(j.url, from: j.from, line0: j.line0, seen: seenBy[j.sid] ?? [])
            if chunk.rewind {
                let full = Self.readChunk(j.url, from: 0, line0: 0, seen: [])
                return (full.rows, full.done, full.lines, true)
            }
            return (chunk.rows, chunk.done, chunk.lines, false)
        }

        let cur = try db.prepare("SELECT id, done FROM src WHERE sid=?")
        let ins = try db.prepare("INSERT INTO talk(src, off, line, ts, kind, peer, agent, uuid, text) VALUES(?,?,?,?,?,?,?,?,?)")
        let delRows = try db.prepare("DELETE FROM talk WHERE src=?"), delSrc = try db.prepare("DELETE FROM src WHERE id=?")
        let newSrc = try db.prepare("INSERT INTO src(sid, path, size, done, lines, head, rules, updated, writer) VALUES(?,?,0,0,0,'',?,?,'echo')")
        let upd = try db.prepare("UPDATE src SET path=?, size=?, done=?, lines=?, head=?, rules=?, updated=?, writer='echo' WHERE id=?")
        let setPath = try db.prepare("UPDATE src SET path=? WHERE id=? AND done=?")
        func tx(_ body: () throws -> Void) throws {
            try db.exec("BEGIN IMMEDIATE")
            do { try body(); try db.exec("COMMIT") } catch { try? db.exec("ROLLBACK"); throw error }
        }
        for (k, path) in moved { try tx { try setPath.run([path, k.id, k.done]) } }
        for (i, j) in jobs.enumerated() {
            let got = read[i]
            let fullRebuild = j.from == 0 || got.rebuilt
            try tx {
                // 事务里再看一眼：别人（另一边的应用、另一个 ech）在我读的时候已经接过了，就不写
                try cur.bind([j.sid])
                let row = try cur.step() ? (id: cur.int(0), done: cur.int(1)) : nil
                guard row?.id == j.old?.id, row?.done ?? 0 == (j.old?.done ?? 0) else { return }
                var id: Int
                if let row {
                    id = row.id
                    if fullRebuild { try delRows.run([id]) }
                } else {
                    try newSrc.run([j.sid, j.url.path, rules, now])
                    id = Int(db.lastID)
                }
                for x in got.rows { try ins.run([id, x.off, x.line, x.ts, x.kind, x.peer, x.agent, x.uuid, x.text]) }
                try upd.run([j.url.path, j.size, got.done, got.lines, head(j.url, got.done), rules, Date().timeIntervalSince1970, id])
                r.changed += 1; r.rows += got.rows.count; r.bytes += fullRebuild ? got.done : (got.done - j.from)
            }
        }
        // 原记录不在了：只清理属于本次负责扫描的路径前缀下的失踪会话，防止误删其他来源
        let gone = known.filter { sid, k in
            guard listed[sid] == nil else { return false }
            let kp = normalizedPath(k.path)
            return managedPrefixes.contains { kp.hasPrefix($0) }
        }
        if !gone.isEmpty {
            try tx { for (_, k) in gone { try delRows.run([k.id]); try delSrc.run([k.id]) } }
            r.removed = gone.count
        }
        r.seconds = Date().timeIntervalSince(t0)
        return r
    }

    // MARK: 回响里用

    /// 回响的种类名（和备份索引 lines.role 一样）对应共享索引的 kind。peer、wake 回响默认不搜
    static let roleOfKind = ["user": "我", "command": "命令", "reply": "AI", "summary": "总结", "recap": "回顾"]
}
