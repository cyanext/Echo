// 把一个会话 jsonl 整理成浏览页面用的数据（meta + turns）。
// 规则见立项方案（需求文档/归档/方案.md）第七节「消息显示规则」，tests/run.sh 拿 tests/expected/ 里的预期结果比对。
import Foundation

enum EchoExport {
    /// 用户消息里由系统注入、不是人打的字，按前缀识别
    static let systemPrefixes = [
        "<system-reminder>", "<command-name>", "<command-message>", "<local-command-stdout>",
        "<local-command-stderr>", "<task-notification>", "<user-prompt-submit-hook>",
        "[Image:", "Caveat:", "[Request interrupted",
    ]

    private static let needles = ["\"type\":\"user\"", "\"type\":\"assistant\"", "\"type\":\"custom-title\"", "\"type\":\"ai-title\"", "\"compact_boundary\"", "\"away_summary\"", "\"queued_command\""].map { Array($0.utf8) }   // 回顾、插话

    /// 逐条回调可能相关的记录（user、assistant、标题），其余 20 多种类型连解析都省掉；第二个参数是行号（从 1 起）
    static func records(_ url: URL, _ body: ([String: Any], Int) -> Void) throws {
        var n = 0
        try EchoLines.each(url) { line in
            n += 1
            let b = EchoLines.trim(line)
            guard needles.contains(where: { EchoLines.has(b, $0) }) else { return }
            guard let d = try? JSONSerialization.jsonObject(with: Data(buffer: b)) as? [String: Any] else { return }
            body(d, n)
        }
    }

    /// 备份里思考过程的占位「[已清理：思考过程，原 3.4 KB]」，返回原来多大（见 EchoSlim）
    static func thinkingCleaned(_ s: String) -> String? {
        let head = "[\(EchoSlim.cleanedKey)：思考过程，原 "
        guard s.hasPrefix(head), s.hasSuffix("]"), !s.contains("\n") else { return nil }
        return String(s.dropFirst(head.count).dropLast())
    }

    static func textOf(_ content: Any?) -> String {
        if let s = content as? String { return s }
        let parts = (content as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.map { $0["text"] as? String ?? "" }
        return parts.joined(separator: "\n")
    }

    static func toolResultText(_ block: [String: Any]) -> String {
        if let s = block["content"] as? String { return s }
        var out: [String] = []
        for b in block["content"] as? [[String: Any]] ?? [] {
            if b["type"] as? String == "text" { out.append(b["text"] as? String ?? "") }
            else if b["type"] as? String == "image" { out.append("[图片]") }
        }
        return out.joined(separator: "\n")
    }

    static func commandLabel(_ text: String) -> String? {
        func grab(_ tag: String) -> String? {
            guard let r = text.range(of: "<\(tag)>"), let e = text.range(of: "</\(tag)>", range: r.upperBound..<text.endIndex) else { return nil }
            return String(text[r.upperBound..<e.lowerBound]).trimmed
        }
        guard let name = grab("command-name") else { return nil }
        return (name + " " + (grab("command-args") ?? "")).trimmed
    }

    /// 用户记录显示成什么：nil 表示挂到工具调用下或不显示
    static func userRole(_ d: [String: Any]) -> (role: String, text: String)? {
        let content = (d["message"] as? [String: Any])?["content"]
        if let list = content as? [[String: Any]], list.contains(where: { $0["type"] as? String == "tool_result" }) { return nil }
        let text = textOf(content).trimmed
        if text.isEmpty { return nil }
        if truthy(d["isCompactSummary"]) { return ("summary", text) }
        if let cmd = commandLabel(text) { return ("command", cmd) }
        let human = (d["origin"] as? [String: Any])?["kind"] as? String == "human"
        if truthy(d["isMeta"]) || systemPrefixes.contains(where: text.hasPrefix) || (!human && text.hasPrefix("<")) {
            return ("system", text)
        }
        return ("user", text)
    }

    /// 给网页的 JSON（见 EchoTranscript.webJSON）
    static func export(_ url: URL, computer: String) throws -> [String: Any] {
        try conversation(url, computer: computer).webJSON()
    }

    /// 给网页的完整载荷：JSON 与按需懒加载的图片表（不把 base64 塞进 session.json）
    static func exportWeb(_ url: URL, computer: String) throws -> (json: [String: Any], media: [String: EchoMedia]) {
        try conversation(url, computer: computer).webPayload()
    }

    /// 从 PNG / GIF / JPEG / WebP 头部解析像素宽高，解析不出返回 (0, 0)
    static func imageSize(_ data: Data) -> (Int, Int) {
        let b = [UInt8](data.prefix(65536))
        if b.count >= 24, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 {
            let w = (Int(b[16]) << 24) | (Int(b[17]) << 16) | (Int(b[18]) << 8) | Int(b[19])
            let h = (Int(b[20]) << 24) | (Int(b[21]) << 16) | (Int(b[22]) << 8) | Int(b[23])
            return (w, h)
        }
        if b.count >= 10, b[0] == 0x47, b[1] == 0x49, b[2] == 0x46, b[3] == 0x38 {
            return (Int(b[6]) | (Int(b[7]) << 8), Int(b[8]) | (Int(b[9]) << 8))
        }
        if b.count >= 30, b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46, b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 {
            let chunk = String(bytes: b[12..<16], encoding: .ascii)
            if chunk == "VP8X" {
                let w = 1 + (Int(b[24]) | (Int(b[25]) << 8) | (Int(b[26]) << 16))
                let h = 1 + (Int(b[27]) | (Int(b[28]) << 8) | (Int(b[29]) << 16))
                return (w, h)
            }
            if chunk == "VP8L", b.count >= 25, b[20] == 0x2F {
                let bits = UInt32(b[21]) | (UInt32(b[22]) << 8) | (UInt32(b[23]) << 16) | (UInt32(b[24]) << 24)
                return (Int(bits & 0x3FFF) + 1, Int((bits >> 14) & 0x3FFF) + 1)
            }
            if chunk == "VP8 ", b.count >= 30, b[23] == 0x9D, b[24] == 0x01, b[25] == 0x2A {
                let w = (Int(b[26]) | (Int(b[27]) << 8)) & 0x3FFF
                let h = (Int(b[28]) | (Int(b[29]) << 8)) & 0x3FFF
                return (w, h)
            }
        }
        if b.count >= 4, b[0] == 0xFF, b[1] == 0xD8 {
            var i = 2
            while i + 8 < b.count {
                if b[i] != 0xFF { i += 1; continue }
                while i < b.count, b[i] == 0xFF { i += 1 }
                guard i < b.count else { break }
                let m = b[i]; i += 1
                if m == 0xD9 || m == 0xDA { break }
                if m == 0x01 || (m >= 0xD0 && m <= 0xD7) { continue }
                guard i + 1 < b.count else { break }
                let len = (Int(b[i]) << 8) | Int(b[i + 1])
                guard len >= 2, i + len <= b.count else { break }
                if (m >= 0xC0 && m <= 0xC3) || (m >= 0xC5 && m <= 0xC7) || (m >= 0xC9 && m <= 0xCB) || (m >= 0xCD && m <= 0xCF), len >= 7 {
                    let h = (Int(b[i + 3]) << 8) | Int(b[i + 4])
                    let w = (Int(b[i + 5]) << 8) | Int(b[i + 6])
                    return (w, h)
                }
                i += len
            }
        }
        return (0, 0)
    }

    static func decodeDataURLImage(_ urlStr: String, id: String) -> EchoMedia? {
        guard urlStr.hasPrefix("data:image/"), let comma = urlStr.firstIndex(of: ",") else { return nil }
        let header = String(urlStr[urlStr.index(urlStr.startIndex, offsetBy: 5)..<comma])
        guard header.hasSuffix(";base64") else { return nil }
        let mime = String(header.dropLast(7))
        let b64 = String(urlStr[urlStr.index(after: comma)...])
        guard let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), !data.isEmpty else { return nil }
        let (w, h) = imageSize(data)
        return EchoMedia(id: id, mime: mime, data: data, width: w, height: h)
    }

    static func claudeImages(from content: Any?, prefix: String) -> [EchoMedia] {
        var out: [EchoMedia] = []
        for (i, b) in (content as? [[String: Any]] ?? []).enumerated() where b["type"] as? String == "image" {
            guard let src = b["source"] as? [String: Any], src["type"] as? String == "base64",
                  let raw = src["data"] as? String, !raw.isEmpty,
                  let data = Data(base64Encoded: raw, options: .ignoreUnknownCharacters), !data.isEmpty else { continue }
            let mime = (src["media_type"] as? String).flatMap { $0.hasPrefix("image/") ? $0 : nil } ?? "image/png"
            let (w, h) = imageSize(data)
            out.append(EchoMedia(id: "\(prefix)-\(i)", mime: mime, data: data, width: w, height: h))
        }
        return out
    }

    static func codexImages(from content: Any?, prefix: String) -> [EchoMedia] {
        var out: [EchoMedia] = []
        for (i, c) in (content as? [Any] ?? []).enumerated() {
            guard let b = c as? [String: Any], b["type"] as? String == "input_image",
                  let u = b["image_url"] as? String,
                  let m = decodeDataURLImage(u, id: "\(prefix)-\(i)") else { continue }
            out.append(m)
        }
        return out
    }

    /// 整理一个会话：按文件特征交给对应供应商解析成统一的 EchoTranscript
    static func conversation(_ url: URL, computer: String) throws -> EchoTranscript {
        try EchoProviders.detect(file: url).parseConversation(url, computer: computer)
    }

    /// Claude Code 会话解析
    static func claudeConversation(_ url: URL, computer: String) throws -> EchoTranscript {
        var meta = EchoTranscript.Meta(id: String(url.lastPathComponent.dropLast(6)), computer: computer)
        var turns: [EchoTurn] = [], msgIds: [String?] = []   // msgIds 和 turns 一一对应：回复的 message.id，拆成几行写入的按它合并
        var tools: [String: (turn: Int, block: Int)] = [:]
        var seen = Set<String>(), seenNil = false   // 已处理的 uuid，去重（没有 uuid 的只留第一条）
        var trigger = ""                            // 上一条压缩记录的触发方式（auto、manual），记到紧跟着的阶段总结上
        func add(_ t: EchoTurn, _ msgId: String? = nil) { turns.append(t); msgIds.append(msgId) }
        /// 没见过的才处理
        func first(_ d: [String: Any]) -> Bool {
            if let uid = d["uuid"] as? String { return seen.insert(uid).inserted }
            if seenNil { return false }
            seenNil = true
            return true
        }

        try records(url) { d, ln in
            let t = d["type"] as? String
            if t == "system", d["subtype"] as? String == "compact_boundary" {
                trigger = (d["compactMetadata"] as? [String: Any])?["trigger"] as? String ?? ""
                return
            }
            if let q = queuedPrompt(d) {
                // 你在 AI 干活时插进来的消息：显示成你的消息
                guard first(d) else { return }
                add(EchoTurn(role: .user, ts: d["timestamp"] as? String ?? "", text: q, line: ln))
                return
            }
            if t == "system", d["subtype"] as? String == "away_summary" {
                // 回顾（recap）：离开一阵回来时 Claude 写的阶段小结，去掉末尾的「(disable recaps in /config)」
                let text = (d["content"] as? String ?? "").replacingOccurrences(of: #"\s*\(disable recaps in /config\)\s*$"#, with: "", options: .regularExpression).trimmed
                guard !text.isEmpty, first(d) else { return }
                add(EchoTurn(role: .recap, ts: d["timestamp"] as? String ?? "", text: text, line: ln))
                return
            }
            if t == "custom-title" { meta.title = d["customTitle"] as? String ?? "" }
            else if t == "ai-title" { meta.aiTitle = d["aiTitle"] as? String ?? "" }
            guard t == "user" || t == "assistant", first(d) else { return }
            let ts = d["timestamp"] as? String ?? ""
            if meta.start.isEmpty { meta.start = ts }
            if !ts.isEmpty { meta.end = ts }
            if meta.cwd.isEmpty { meta.cwd = d["cwd"] as? String ?? "" }
            if meta.gitBranch.isEmpty { meta.gitBranch = d["gitBranch"] as? String ?? "" }
            let message = d["message"] as? [String: Any] ?? [:]

            if t == "assistant" {
                // 同一条回复会拆成多行写入，按 message.id 合并
                let msgId = message["id"] as? String
                if !(turns.last?.role == .assistant && msgIds.last! == msgId) { add(EchoTurn(role: .assistant, ts: ts, line: ln), msgId) }
                let ti = turns.count - 1
                for b in message["content"] as? [[String: Any]] ?? [] {
                    switch b["type"] as? String {
                    case "text":
                        guard let s = b["text"] as? String else { break }
                        if let size = thinkingCleaned(s) { turns[ti].blocks.append(EchoBlock(kind: .thinking, cleaned: size, line: ln)) }
                        else if !s.trimmed.isEmpty { turns[ti].blocks.append(EchoBlock(kind: .text, text: s, line: ln)) }
                    case "thinking":
                        if let s = b["thinking"] as? String, !s.trimmed.isEmpty { turns[ti].blocks.append(EchoBlock(kind: .thinking, text: s, line: ln)) }
                    case "tool_use":
                        if let id = b["id"] as? String { tools[id] = (ti, turns[ti].blocks.count) }
                        turns[ti].blocks.append(EchoBlock(kind: .tool, name: b["name"] as? String ?? "", input: b["input"] ?? [String: Any](), line: ln))
                    default: break
                    }
                }
                return
            }

            // user：工具结果挂到对应的工具调用下面
            if let list = message["content"] as? [[String: Any]], list.contains(where: { $0["type"] as? String == "tool_result" }) {
                for (ri, b) in list.enumerated() where b["type"] as? String == "tool_result" {
                    if let id = b["tool_use_id"] as? String, let at = tools[id] {
                        turns[at.turn].blocks[at.block].result = toolResultText(b)
                        turns[at.turn].blocks[at.block].isError = truthy(b["is_error"])
                        let imgs = claudeImages(from: b["content"], prefix: "tr\(ln)-\(ri)")
                        if !imgs.isEmpty { turns[at.turn].blocks[at.block].media += imgs }
                    }
                }
                return
            }
            let imgs = claudeImages(from: message["content"], prefix: "u\(ln)")
            if let (role, text) = userRole(d), let r = EchoTurn.Role(rawValue: role) {
                var turn = EchoTurn(role: r, ts: ts, text: text, line: ln)
                if r == .user { turn.media = imgs }
                if r == .summary { turn.trigger = trigger; trigger = "" }
                add(turn)
            } else if !imgs.isEmpty {
                add(EchoTurn(role: .user, ts: ts, text: "", line: ln, media: imgs))
            }
        }

        turns.removeAll { $0.role == .assistant && $0.blocks.isEmpty }
        if meta.title.isEmpty {
            meta.title = !meta.aiTitle.isEmpty ? meta.aiTitle : turns.first(where: { $0.role == .user })?.text.prefix40 ?? meta.id
        }
        return EchoTranscript(meta: meta, turns: turns)
    }

    /// 和 Python 的真值判断一致：nil、false、0、空字符串都算假
    static func truthy(_ v: Any?) -> Bool {
        switch v {
        case nil, is NSNull: return false
        case let b as Bool: return b
        case let n as NSNumber: return n.doubleValue != 0
        case let s as String: return !s.isEmpty
        default: return true
        }
    }
}

// MARK: - Codex

extension EchoExport {
    private struct Stop: Error {}

    /// 第一行是 session_meta 的是 Codex 的会话
    static func isCodexFile(_ url: URL) throws -> Bool {
        var codex = false
        do {
            try EchoLines.each(url) { line in
                codex = ((try? JSONSerialization.jsonObject(with: Data(buffer: EchoLines.trim(line)))) as? [String: Any])?["type"] as? String == "session_meta"
                throw Stop()
            }
        } catch is Stop {}
        return codex
    }

    /// 会话里我的第一条消息（按文件特征交给对应供应商读）：Claude、Codex、Antigravity 共用
    static func firstUserText(_ url: URL) -> String? {
        (try? EchoProviders.detect(file: url))?.firstUserText(url)
    }

    /// Claude / Codex 会话的第一条用户消息（只读到它为止）：Claude 的斜杠命令写成「/ech context …」，Codex 去掉系统注入的段落
    static func claudeCodexFirstUserText(_ url: URL) -> String? {
        var text: String?
        do {
            try EchoLines.each(url) { line in
                guard let d = (try? JSONSerialization.jsonObject(with: Data(buffer: EchoLines.trim(line)))) as? [String: Any] else { return }
                if d["type"] as? String == "user", let r = userRole(d), r.role == "user" || r.role == "command" { text = r.text }
                else if d["type"] as? String == "response_item", let p = d["payload"] as? [String: Any],
                        p["type"] as? String == "message", p["role"] as? String == "user" {
                    let h = codexUserParts(p).human
                    if !h.isEmpty { text = h }
                }
                if text != nil { throw Stop() }
            }
        } catch {}
        return text
    }

    private static let codexSystemPrefixes = ["<", "# AGENTS.md", "Host notice:"]
    private static let codexRequest = try! NSRegularExpression(pattern: #"\n## My request[^\n]*:\n"#)
    private static let cleanedText = try! NSRegularExpression(pattern: #"^\[已清理：(.+)\]$"#)

    /// 「[已清理：工具参数，原 3.4 KB]」里的「工具参数，原 3.4 KB」
    static func cleanedInner(_ s: String) -> String? {
        let ns = s as NSString
        guard let m = cleanedText.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    /// 从会话文件往上找 session_index.jsonl，取这个会话最后一次的名字
    static func codexTitle(_ url: URL, _ sid: String) -> String {
        var d = url.standardizedFileURL.deletingLastPathComponent()
        for _ in 0..<5 {
            let f = d.appendingPathComponent("session_index.jsonl")
            if FileManager.default.fileExists(atPath: f.path) {
                var name = ""
                try? EchoLines.each(f) { line in
                    guard let o = (try? JSONSerialization.jsonObject(with: Data(buffer: EchoLines.trim(line)))) as? [String: Any],
                          o["id"] as? String == sid, let n = o["thread_name"] as? String, !n.isEmpty else { return }
                    name = n
                }
                return name
            }
            d = d.deletingLastPathComponent()
        }
        return ""
    }

    private static func lstrip(_ s: String) -> Substring { s.drop(while: { $0.isWhitespace }) }

    /// 一条 user 消息拆成（人打的字，系统注入的段落）
    /// 你在 AI 干活时插进来的消息（attachment 里 origin 是 human 的 queued_command），返回原话；不是返回 nil。
    /// 备份清理过的（0.10 以前按系统记录清了，只剩 type）从 rendered 里那句固定开头后面取回
    static func queuedPrompt(_ d: [String: Any]) -> String? {
        guard d["type"] as? String == "attachment", let a = d["attachment"] as? [String: Any], a["type"] as? String == "queued_command" else { return nil }
        if let o = a["origin"] as? [String: Any] {
            guard o["kind"] as? String == "human" else { return nil }
            var p = a["prompt"] as? String
            if let list = a["prompt"] as? [[String: Any]] { p = list.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String ?? "" : nil }.joined(separator: "\n") }
            let s = p?.trimmed ?? ""
            return s.isEmpty ? nil : s
        }
        guard a["origin"] == nil else { return nil }
        for r in d["rendered"] as? [[String: Any]] ?? [] {
            let c = r["content"] as? String ?? ""
            guard let m = queuedRendered.firstMatch(in: c, range: NSRange(c.startIndex..., in: c)), let rg = Range(m.range(at: 1), in: c) else { continue }
            let s = String(c[rg]).trimmed
            return s.isEmpty ? nil : s
        }
        return nil
    }
    private static let queuedRendered = try! NSRegularExpression(pattern: #"The user sent a new message while you were working:\n([\s\S]*?)\n\nThis is how Claude Code surfaces"#)

    static func codexUserParts(_ p: [String: Any]) -> (human: String, system: String) {
        let kinds = (p["internal_chat_message_metadata_passthrough"] as? [String: Any])?["content_item_kinds"] as? [Any] ?? []
        var human: [String] = [], system: [String] = []
        for (i, c) in (p["content"] as? [Any] ?? []).enumerated() {
            guard let c = c as? [String: Any], c["type"] as? String == "input_text" else { continue }
            var text = c["text"] as? String ?? ""
            let kind = i < kinds.count ? kinds[i] as? String : nil
            let isUser = (kind?.isEmpty == false) ? kind == "user.text" : !codexSystemPrefixes.contains(where: { lstrip(text).hasPrefix($0) })
            if isUser {
                let ns = text as NSString
                if let m = codexRequest.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                    system.append(ns.substring(to: m.range.location).trimmed)
                    text = ns.substring(from: m.range.location + m.range.length)
                }
            }
            if isUser { human.append(text.trimmed) } else { system.append(text.trimmed) }
        }
        return (human.filter { !$0.isEmpty }.joined(separator: "\n"), system.filter { !$0.isEmpty }.joined(separator: "\n\n"))
    }

    /// 工具参数：JSON 字符串解开；清理掉的写成和 Claude 一样的 {已清理: …}
    static func codexInput(_ v: Any?) -> Any {
        if let s = v as? String {
            if let inner = cleanedInner(s) { return ["已清理": inner] }
            if let o = (try? JSONSerialization.jsonObject(with: Data(s.utf8), options: .fragmentsAllowed)) as? [String: Any] { return o }
            return ["input": s]
        }
        if let d = v as? [String: Any] { return d }
        return ["input": v ?? NSNull()]
    }

    static func codexOutput(_ v: Any?) -> String {
        if let s = v as? String { return s }
        var out: [String] = []
        for b in v as? [Any] ?? [] {
            guard let b = b as? [String: Any] else { continue }
            if let t = b["type"] as? String, t == "input_text" || t == "output_text" { out.append(b["text"] as? String ?? "") }
            else if b["type"] as? String == "input_image" { out.append("[图片]") }
        }
        return out.joined(separator: "\n")
    }

    static func codexConversation(_ url: URL, computer: String) throws -> EchoTranscript {
        var meta = EchoTranscript.Meta(computer: computer, app: "codex")
        var turns: [EchoTurn] = []
        var ln = 0
        var tools: [String: (turn: Int, block: Int)] = [:]
        var cur: Int?   // 正在拼的这一轮回复在 turns 里的位置
        func reply(_ ts: String) -> Int {
            if let cur { return cur }
            turns.append(EchoTurn(role: .assistant, ts: ts, line: ln))
            cur = turns.count - 1
            return cur!
        }
        let needles = ["\"type\":\"response_item\"", "\"type\":\"session_meta\"", "\"type\":\"compacted\""].map { Array($0.utf8) }
        try EchoLines.each(url) { line in
            ln += 1
            let b = EchoLines.trim(line)
            guard needles.contains(where: { EchoLines.has(b, $0) }),
                  let d = (try? JSONSerialization.jsonObject(with: Data(buffer: b))) as? [String: Any],
                  let p = d["payload"] as? [String: Any] else { return }
            let t = d["type"] as? String, ts = d["timestamp"] as? String ?? ""
            if t == "session_meta" {
                if meta.id.isEmpty { meta.id = p["id"] as? String ?? "" }
                if meta.cwd.isEmpty { meta.cwd = p["cwd"] as? String ?? "" }
                if let g = p["git"] as? [String: Any], meta.gitBranch.isEmpty { meta.gitBranch = g["branch"] as? String ?? "" }
                return
            }
            if t == "compacted" {
                let m = (p["message"] as? String ?? "").trimmed
                if !m.isEmpty { turns.append(EchoTurn(role: .summary, ts: ts, text: m, trigger: "auto", line: ln)); cur = nil }
                return
            }
            guard t == "response_item" else { return }
            let pt = p["type"] as? String
            if pt == "message", p["role"] as? String == "user" {
                let (human, system) = codexUserParts(p)
                let imgs = codexImages(from: p["content"], prefix: "u\(ln)")
                if !system.isEmpty { turns.append(EchoTurn(role: .system, ts: ts, text: system, line: ln)) }
                if !human.isEmpty || !imgs.isEmpty { turns.append(EchoTurn(role: .user, ts: ts, text: human, line: ln, media: imgs)) }
                if !human.isEmpty || !system.isEmpty || !imgs.isEmpty {
                    if meta.start.isEmpty { meta.start = ts }
                    meta.end = ts
                    cur = nil
                }
                return
            }
            switch pt {
            case "message" where p["role"] as? String == "assistant":
                for c in p["content"] as? [Any] ?? [] {
                    guard let c = c as? [String: Any], c["type"] as? String == "output_text", let x = c["text"] as? String, !x.trimmed.isEmpty else { continue }
                    turns[reply(ts)].blocks.append(EchoBlock(kind: .text, text: x, line: ln))
                }
                if !ts.isEmpty { meta.end = ts }
            case "reasoning":
                if let enc = p["encrypted_content"] as? String, let inner = cleanedInner(enc), inner.hasPrefix("思考过程，原 ") {
                    turns[reply(ts)].blocks.append(EchoBlock(kind: .thinking, cleaned: String(inner.dropFirst("思考过程，原 ".count)), line: ln))
                } else {
                    let text = (p["summary"] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).map { $0["text"] as? String ?? "" } }.joined(separator: "\n\n")
                    if !text.trimmed.isEmpty { turns[reply(ts)].blocks.append(EchoBlock(kind: .thinking, text: text, line: ln)) }
                }
            case "function_call", "custom_tool_call", "web_search_call", "tool_search_call":
                var blk = EchoBlock(kind: .tool, line: ln)
                if pt == "function_call" { blk.name = p["name"] as? String ?? ""; blk.input = codexInput(p["arguments"]) }
                else if pt == "custom_tool_call" { blk.name = p["name"] as? String ?? ""; blk.input = codexInput(p["input"]) }
                else {
                    blk.name = String(pt!.dropLast(5))
                    let a = p["action"]
                    blk.input = EchoExport.truthy(a) ? a! : [String: Any]()
                }
                let ti = reply(ts)
                if let id = p["call_id"] as? String, !id.isEmpty { tools[id] = (ti, turns[ti].blocks.count) }
                turns[ti].blocks.append(blk)
            case "function_call_output", "custom_tool_call_output":
                if let id = p["call_id"] as? String, let at = tools[id] {
                    turns[at.turn].blocks[at.block].result = codexOutput(p["output"])
                    let imgs = codexImages(from: p["output"], prefix: "tr\(ln)")
                    if !imgs.isEmpty { turns[at.turn].blocks[at.block].media += imgs }
                }
            default: break
            }
        }
        turns.removeAll { $0.role == .assistant && $0.blocks.isEmpty }
        let title = codexTitle(url, meta.id)
        meta.title = !title.isEmpty ? title : turns.first(where: { $0.role == .user })?.text.prefix40 ?? meta.id
        return EchoTranscript(meta: meta, turns: turns)
    }
}

/// 整理好的一个会话（EchoExport.conversation）：索引、ech read、总览取提交都用它；json() 是给网页的样子
struct EchoTranscript {
    struct Meta {
        var id = "", title = "", aiTitle = "", cwd = "", gitBranch = "", start = "", end = "", computer = ""
        var app: String?   // Codex 的写 "codex"，Claude 的没有这一项
    }
    var meta: Meta
    var turns: [EchoTurn]

    /// 给网页的：json() 加上网页要用、规则在 Swift 里的几项（提交、版本号、内嵌图片索引），网页脚本只显示，不再自己算。
    func webJSON() -> [String: Any] { webPayload().json }

    func webPayload() -> (json: [String: Any], media: [String: EchoMedia]) {
        var d = json()
        var made: [Int: String] = [:]   // 行号 → 这一行第一次提交的说明
        for c in EchoIndex.commits(turns, cwd: meta.cwd) where made[c.line] == nil { made[c.line] = c.subject }
        let hasMedia = turns.contains { !$0.media.isEmpty || $0.blocks.contains { !$0.media.isEmpty } }
        guard !made.isEmpty || hasMedia else { return (d, [:]) }
        let mods = made.isEmpty ? Set<String>() : EchoCLI.modules(try? EchoCLI.openIndex())
        var mediaMap: [String: EchoMedia] = [:]
        func picRefs(_ list: [EchoMedia]) -> [[String: Any]] {
            list.map { m in
                mediaMap[m.id] = m
                var x: [String: Any] = ["id": m.id]
                if m.width > 0 && m.height > 0 { x["w"] = m.width; x["h"] = m.height }
                return x
            }
        }
        d["turns"] = turns.map { t -> [String: Any] in
            var x = t.json()
            if !t.media.isEmpty { x["pics"] = picRefs(t.media) }
            guard t.role == .assistant else { return x }
            x["blocks"] = t.blocks.map { b -> [String: Any] in
                var y = b.json()
                if b.kind == .tool, let s = made[b.line], !s.hasPrefix("Merge"), !s.hasPrefix("合并") {
                    y["commit"] = s
                    if let v = EchoCLI.versionNames([(subject: s, repo: "")], mods).first { y["ver"] = v }
                }
                if !b.media.isEmpty { y["pics"] = picRefs(b.media) }
                return y
            }
            return x
        }
        return (d, mediaMap)
    }

    /// 整理结果原样转成 JSON（回归测试拿它对照预期文件）
    func json() -> [String: Any] {
        var m: [String: Any] = ["id": meta.id, "title": meta.title, "aiTitle": meta.aiTitle, "cwd": meta.cwd, "gitBranch": meta.gitBranch,
                                "start": meta.start, "end": meta.end, "computer": meta.computer]
        if let app = meta.app { m["app"] = app }
        return ["meta": m, "turns": turns.map { $0.json() }]
    }
}

/// 会话里保留的图片附件（不进预期 JSON，只给网页懒加载）
struct EchoMedia {
    let id: String
    let mime: String
    let data: Data
    let width: Int
    let height: Int
}

/// 一条消息：回复（assistant）由几个块组成，其余只有文字。line 是在会话文件里第几行（从 1 起）
struct EchoTurn {
    /// user 我说的，summary 阶段总结，recap 回顾，command 斜杠命令，system 系统注入的
    enum Role: String { case user, assistant, system, summary, command, recap }
    var role: Role
    var ts: String
    var text = ""
    var trigger: String?   // 阶段总结：压缩是自动（auto）还是手动（manual）触发的
    var blocks: [EchoBlock] = []
    var line = 0
    var media: [EchoMedia] = []

    func json() -> [String: Any] {
        if role == .assistant { return ["role": role.rawValue, "ts": ts, "blocks": blocks.map { $0.json() }] }
        if let trigger { return ["role": role.rawValue, "ts": ts, "text": text, "trigger": trigger] }
        return ["role": role.rawValue, "ts": ts, "text": text]
    }
}

/// 回复里的一块：文字、思考过程、工具调用（带结果）
struct EchoBlock {
    enum Kind: String { case text, thinking, tool }
    var kind: Kind
    var text = ""
    var cleaned: String?        // 备份里清理掉的思考过程：原来多大
    var name = ""
    var input: Any = [String: Any]()   // 工具参数，原样的 JSON
    var result: String?         // 工具结果，没等到时是 nil
    var isError = false
    var line = 0
    var media: [EchoMedia] = []

    func json() -> [String: Any] {
        if kind == .tool { return ["kind": "tool", "name": name, "input": input, "result": result ?? NSNull(), "isError": isError] }
        if let cleaned { return ["kind": kind.rawValue, "text": text, "cleaned": cleaned] }
        return ["kind": kind.rawValue, "text": text]
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    /// 前 40 个字符（按 Unicode 码点数，和 Python 的 [:40] 一致）
    var prefix40: String { String(String.UnicodeScalarView(unicodeScalars.prefix(40))) }
}
