// 从这里分支：对话页某一轮回答下面点分支，复制 /ech context <会话> <轮次>；新会话运行它，只读到这一轮为止，
// 写成 Claude Code 压缩后摘要的样子，看不出被截过。之后这个会话再用 ech 查原会话，这一轮之后的内容不出现
// （按它自己的第一条消息认，见 callerBranch）
import Foundation

enum EchoBranch {
    /// 复制给新会话的提示词：Claude、Codex 都认 /ech（Codex 按 skill 说明调起），同一条能粘到任一边；会话 ID 写 8 位
    static func prompt(sid: String, turn: Int) -> String {
        "/ech context \(String(sid.prefix(8))) \(turn)"
    }

    /// 会话第一条消息是分支提示词时：原会话 ID（前缀）和轮次。后面接着写的要求不管
    static func parse(_ text: String) -> (sid: String, turn: Int)? {
        let t = text.trimmed
        guard t.hasPrefix("/ech context ") || t.hasPrefix("$ech context ") else { return nil }
        let p = t.dropFirst(13).split(whereSeparator: { $0 == " " || $0 == "\n" })
        guard p.count >= 2, p[0].count >= 4, let n = Int(p[1].prefix(while: \.isNumber)), n > 0 else { return nil }   // 「2加 1」：轮次后面紧接着打字
        return (String(p[0]), n)
    }

    /// 第 n 轮（从 1 起）：我的第 n 条消息到下一条之前，和对话页标题栏「N 次提问」同一个数法。
    /// 返回这一轮我的消息在第几行、这一轮到第几行为止（最后一轮到文件末尾）
    static func turnRange(_ turns: [EchoTurn], _ n: Int) -> (start: Int, end: Int)? {
        let users = turns.filter { $0.role == .user }
        guard n >= 1, n <= users.count else { return nil }
        return (users[n - 1].line, n < users.count ? users[n].line - 1 : Int.max)
    }

    static func userCount(_ turns: [EchoTurn]) -> Int { turns.filter { $0.role == .user }.count }

    // MARK: ech context <会话> <轮次>

    /// 写给新会话读的内容：照 Claude Code 压缩后摘要的格式分节，不写电脑、会话 ID，也不写「截到第几轮」。
    /// sid8 用在「查更早的对话」那一行；commit 是这一轮时会话里最近一次提交（提交号、仓库），没有就不写
    static func context(_ turns: [EchoTurn], _ n: Int, sid8: String, cwd: String, commit: (hash: String, dir: String)?,
                        recentBudget: Int = 15_000, lastBudget: Int = 20_000) -> String? {
        guard let r = turnRange(turns, n) else { return nil }
        // 这一轮为止的：回复按块的行号截
        var kept: [EchoTurn] = []
        for t in turns {
            if t.role == .assistant {
                var t = t
                t.blocks = t.blocks.filter { $0.line <= r.end }
                if !t.blocks.isEmpty { kept.append(t) }
            } else if t.line <= r.end { kept.append(t) }
        }
        // 这一轮之前最近一次压缩：之前的只在它的摘要里（这一轮当中压缩的不算，这一轮要写全文）
        let summary = kept.last { $0.role == .summary && $0.line < r.start }
        let lo = summary?.line ?? 0
        func after(_ t: EchoTurn) -> Bool { t.role == .assistant ? (t.blocks.first?.line ?? t.line) > lo : t.line > lo }
        let since = kept.filter(after)

        // 一轮一组：我的消息加后面的回复；压缩之后、第一条我的消息之前的回复也算一组
        var groups: [[EchoTurn]] = []
        for t in since where t.role == .user || t.role == .assistant {
            if t.role == .user || groups.isEmpty { groups.append([t]) } else { groups[groups.count - 1].append(t) }
        }
        let current = groups.last.flatMap { $0.first?.role == .user ? $0 : nil }
        let earlier = current == nil ? groups : Array(groups.dropLast())

        var out = ["本会话接着之前的对话继续。下面是之前对话的摘要。", "", "摘要："]
        var no = 0
        func section(_ title: String, _ body: [String]) {
            guard !body.isEmpty else { return }
            no += 1
            out.append("\(no). \(title)：")
            out += body
            out.append("")
        }
        if let s = summary { section("之前的摘要（上一次压缩时写的）", indent(summaryBody(s.text))) }
        let files = touched(since, cwd: cwd)
        section("文件", files.map { "   - \($0.path)（\($0.changed ? "改过" : "读过")）" })
        // 压缩之后的对话：放得下（约 1.5 万字）就全给，会话不长时等于完整的对话；放不下时从最近的往前取，末尾写怎么查更早的
        var recent: [String] = []
        var used = 0, taken = 0
        for g in earlier.reversed() {
            let chunk = render(g)
            let size = chunk.reduce(0) { $0 + $1.count }
            if taken > 0, used + size > recentBudget { break }
            recent = chunk + recent
            used += size
            taken += 1
        }
        let all = taken == earlier.count
        if !all {
            recent.append("   （更早的对话：ech segs \(sid8) 列出各段，ech read \(sid8)#<段号> 读一段，ech find <关键词> --session \(sid8) 按关键词搜）")
        }
        // 用户的消息：对话没给全时才列（给全了对话里都有）
        if !all { section("用户的消息", since.filter { $0.role == .user }.map { "   - " + oneLine($0.text, 200) }) }
        section("待办", todos(kept))

        section(all ? "之前的对话" : "最近的对话", recent)

        var work: [String] = []
        if let g = current {
            let ask = g[0].text.trimmed
            let answer = g.dropFirst().flatMap(\.blocks).filter { $0.kind == .text }.map { $0.text.trimmed }.joined(separator: "\n\n")
            work.append("   用户最后说：")
            work += indent(ask)
            if !answer.isEmpty {
                work.append("   回答是：")
                var a = answer
                if a.count > lastBudget {
                    let lines = g.dropFirst().flatMap(\.blocks).map(\.line)
                    a = String(a.prefix(lastBudget / 2)) + "\n……（中间 \(a.count - lastBudget) 字略去：ech read \(sid8)#L\(lines.min() ?? 0)-\(lines.max() ?? 0)）\n" + String(a.suffix(lastBudget / 2))
                }
                work += indent(a)
            }
        }
        if let c = commit { work.append("   仓库当时在提交 \(String(c.hash.prefix(7)))（\((c.dir as NSString).lastPathComponent)）。") }
        section("当前工作", work)
        while out.last == "" { out.removeLast() }
        return out.joined(separator: "\n")
    }

    /// 阶段总结去掉 Claude Code 加的开头套话（「This session is being continued…」和工具清单），只留「Summary:」后面的
    static func summaryBody(_ t: String) -> String {
        if let r = t.range(of: "\nSummary:") { return String(t[r.upperBound...]).trimmed }
        return t.trimmed
    }

    static func indent(_ s: String) -> [String] { s.split(separator: "\n", omittingEmptySubsequences: false).map { "   " + $0 } }

    static func oneLine(_ s: String, _ n: Int) -> String {
        let t = s.trimmed.replacingOccurrences(of: "\n", with: " ")
        return t.count > n ? String(t.prefix(n)) + "……" : t
    }

    /// 一轮写成几行：用户、回答（时间北京时间），工具调用一行概述
    static func render(_ g: [EchoTurn]) -> [String] {
        var out: [String] = []
        for t in g {
            if t.role == .user {
                out.append("   [\(EchoCLI.hm(t.ts))] 用户：" + oneLine(t.text, 600))
                continue
            }
            for b in t.blocks {
                switch b.kind {
                case .text: out.append("   [\(EchoCLI.hm(t.ts))] 回答：" + oneLine(b.text, 800))
                case .tool: out.append("     · 工具 " + oneLine(EchoIndex.toolLine(b.name, b.input), 200))
                case .thinking: break
                }
            }
        }
        return out
    }

    /// 改过、读过的文件：Claude 的 Edit、Write、MultiEdit、NotebookEdit 算改过，Read 算读过；Codex 的 apply_patch 按补丁头算改过。
    /// 文件夹里的写相对路径，按第一次出现的先后
    static func touched(_ turns: [EchoTurn], cwd: String) -> [(path: String, changed: Bool)] {
        var order: [String] = [], changed: [String: Bool] = [:]
        func add(_ p: String, _ c: Bool) {
            guard !p.isEmpty else { return }
            let rel = !cwd.isEmpty && p.hasPrefix(cwd + "/") ? String(p.dropFirst(cwd.count + 1)) : p
            if changed[rel] == nil { order.append(rel) }
            changed[rel] = (changed[rel] ?? false) || c
        }
        for t in turns where t.role == .assistant {
            for b in t.blocks where b.kind == .tool {
                let d = b.input as? [String: Any] ?? [:]
                switch b.name {
                case "Edit", "Write", "MultiEdit": add(d["file_path"] as? String ?? "", true)
                case "NotebookEdit": add(d["notebook_path"] as? String ?? "", true)
                case "Read": add(d["file_path"] as? String ?? "", false)
                case "apply_patch":
                    let patch = b.input as? String ?? d["input"] as? String ?? d["patch"] as? String ?? ""
                    for l in patch.split(separator: "\n") {
                        for h in ["*** Update File: ", "*** Add File: ", "*** Delete File: "] where l.hasPrefix(h) { add(String(l.dropFirst(h.count)), true) }
                    }
                default: break
                }
            }
        }
        return order.map { ($0, changed[$0]!) }
    }

    /// 这一轮时的待办：最后一次 TodoWrite（Codex 是 update_plan）
    static func todos(_ turns: [EchoTurn]) -> [String] {
        for t in turns.reversed() where t.role == .assistant {
            for b in t.blocks.reversed() where b.kind == .tool && (b.name == "TodoWrite" || b.name == "update_plan") {
                let d = b.input as? [String: Any] ?? [:]
                let list = d["todos"] as? [[String: Any]] ?? d["plan"] as? [[String: Any]] ?? []
                let state = ["completed": "完成", "in_progress": "进行中", "pending": "未开始"]
                return list.map { "   - [\(state[$0["status"] as? String ?? ""] ?? "未开始")] " + oneLine($0["content"] as? String ?? $0["step"] as? String ?? "", 200) }
            }
        }
        return []
    }

    // MARK: 分支关系：新会话之后再查原会话，这一轮之后的不出现

    /// 正在调 ech 的会话：Claude Code 放在环境变量 CLAUDE_CODE_SESSION_ID 里，Codex 放在 CODEX_THREAD_ID 里。
    /// 两个都有时（在 Claude Code 里开的 Codex）两个都看
    static var callers: [String] {
        let env = ProcessInfo.processInfo.environment
        return ["CODEX_THREAD_ID", "CLAUDE_CODE_SESSION_ID"].compactMap { env[$0] }.filter { !$0.isEmpty }
    }

    /// 调 ech 的会话是从哪个会话第几轮分出来的：读它自己本机会话文件里的第一条消息，是分支提示词才算。
    /// 不另外记（Codex 的沙盒不让 ech 往回响的支持目录写），每次运行读一次
    static let callerBranch: (sid: String, turn: Int)? = callers.lazy.compactMap { localFile($0).flatMap(EchoExport.firstUserText).flatMap(parse) }.first

    /// 本机的会话文件：Claude 在 projects/<目录编码>/<会话 ID>.jsonl，Codex 在 sessions/<年>/<月>/<日>/rollout-…-<会话 ID>.jsonl
    static func localFile(_ id: String) -> URL? {
        let fm = FileManager.default
        let projects = EchoSource.claude.origin
        for d in (try? fm.contentsOfDirectory(atPath: projects.path)) ?? [] {
            let u = projects.appendingPathComponent(d).appendingPathComponent(id + ".jsonl")
            if fm.fileExists(atPath: u.path) { return u }
        }
        let sessions = EchoSource.codex.origin.appendingPathComponent("sessions")
        let e = fm.enumerator(at: sessions, includingPropertiesForKeys: nil)
        while let u = e?.nextObject() as? URL { if u.lastPathComponent.hasSuffix(id + ".jsonl") { return u } }
        return nil
    }

    private static var limits: [String: Int?] = [:]

    /// 正在调 ech 的会话是 sid 分出来的时：原会话只能看到第几行为止（分支那一轮的最后一行，最后一轮是文件末尾）
    static func limit(for sid: String) -> Int? {
        guard let b = callerBranch, sid.hasPrefix(b.sid), !callers.contains(where: sid.hasPrefix) else { return nil }
        if let l = limits[sid] { return l }
        var next: Int?   // 下一轮我的消息在第几行
        if let db = try? EchoIndex.open(readonly: true) {
            try? db.rows("SELECT l.line FROM lines l JOIN files f ON f.id = l.fid WHERE f.sid = ? AND l.role='我' ORDER BY l.line LIMIT 1 OFFSET ?", [sid, b.turn]) { next = $0.int(0) }
        }
        let l = next.map { $0 - 1 } ?? Int.max
        limits[sid] = l
        return l
    }
}

extension EchoBranch {
    /// 对话页要写的分支关系（从索引查，索引没有时都是空的）：
    /// of 这个会话是从哪个会话第几轮分出来的（第一条消息是分支提示词时）；branches 从这个会话分出去的会话，按轮次
    static func relations(sid: String, firstUser: String?) -> (of: [String: Any]?, branches: [[String: Any]]) {
        guard FileManager.default.fileExists(atPath: EchoIndex.url.path), let db = try? EchoIndex.open(readonly: true) else { return (nil, []) }
        var of: [String: Any]?
        if let p = firstUser.flatMap(parse) {
            try? db.rows("SELECT id, path, title FROM files WHERE sid LIKE ? LIMIT 1", [p.sid + "%"]) { r in
                of = ["path": r.text(1), "title": r.text(2), "turn": p.turn]
                try? db.rows("SELECT ts FROM lines WHERE fid=? AND role='我' ORDER BY line LIMIT 1 OFFSET ?", [r.int(0), p.turn - 1]) {
                    if let t = EchoTime.fastEpoch($0.text(0)) { of?["at"] = Int(t * 1000) }
                }
            }
        }
        var branches: [[String: Any]] = []
        let k = String(sid.prefix(8))
        // 别的会话里第一条我的消息是「/ech context <这个会话> <轮次>」的
        try? db.rows("""
            SELECT f.path, f.title, l.text FROM lines l JOIN files f ON f.id = l.fid
            WHERE l.role='我' AND (l.text LIKE ? OR l.text LIKE ?) AND f.sid NOT LIKE ?
              AND l.line = (SELECT MIN(line) FROM lines WHERE fid=l.fid AND role='我') ORDER BY f.start
            """, ["/ech context \(k)%", "$ech context \(k)%", k + "%"]) { r in
            if let p = parse(r.text(2)) { branches.append(["path": r.text(0), "title": r.text(1), "turn": p.turn]) }
        }
        return (of, branches)
    }
}
