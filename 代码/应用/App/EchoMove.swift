// 移动：会话挪到别的文件夹（Claude 挪文件，Codex 只改它库里的文件夹）、目录改名和 ech mv、移动记录、恢复命令。规则见 CLAUDE.md「数据安全」。
import Foundation

/// 移动：把本机会话挪到另一个文件夹，规则见 CLAUDE.md「数据安全」。
/// Claude Code 按工作目录把会话放在 ~/.claude/projects/<目录编码>/ 下，/resume 只找当前文件夹的，所以要挪文件：
/// 原会话和同名目录挪到新文件夹的项目目录，备份跟着挪、备份记录改键；文件内容一行不动。
/// 会话文件里记的工作目录还是旧的，回响用「移动记录」显示新文件夹（EchoMoved）。
/// 只挪本机的；2 分钟内还在写、正在 Claude 里开着、新位置已有同一个会话的不挪。
enum EchoMove {
    struct Paths {
        var original: URL, backup: URL          // 现在的位置
        var newOriginal: URL, newBackup: URL    // 挪到的位置
        var record: URL                         // 备份/<电脑名>/备份记录.json
        var rel: String, newRel: String         // <项目目录>/<会话ID>.jsonl
    }

    /// Claude Code 的项目目录名：路径里字母、数字以外的字符都换成「-」，按 UTF-16 算（中文一个字一个）
    static func projectDirName(_ path: String) -> String {
        String(path.utf16.map { c -> Character in
            (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) ? Character(UnicodeScalar(UInt8(c))) : "-"
        })
    }

    static func paths(for s: EchoSession, to dir: String, source: URL = EchoBackup.source) -> Paths? {
        guard s.computer == EchoPrefs.computerName, s.app.writesSessionFile else { return nil }   // Codex 的会话按日期存，不按文件夹，不挪
        let oldDir = s.url.deletingLastPathComponent().lastPathComponent, name = s.url.lastPathComponent
        let original = source.appendingPathComponent(oldDir).appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: original.path) else { return nil }
        let newDir = projectDirName(dir)
        let backupProjects = s.url.deletingLastPathComponent().deletingLastPathComponent()
        return Paths(original: original, backup: s.url,
                     newOriginal: source.appendingPathComponent(newDir).appendingPathComponent(name),
                     newBackup: backupProjects.appendingPathComponent(newDir).appendingPathComponent(name),
                     record: backupProjects.deletingLastPathComponent().appendingPathComponent("备份记录.json"),
                     rel: oldDir + "/" + name, newRel: newDir + "/" + name)
    }

    /// 正在 Claude 里开着的会话：~/.claude/sessions/<进程号>.json 里记着会话 ID，进程还在运行。
    /// 退出了但父进程没回收的（僵尸进程）不算；进程号被别的进程复用的（启动时间晚于登记的 startedAt）也不算
    static func isOpen(_ sessionId: String, sessionsDir: URL = EchoBackup.source.deletingLastPathComponent().appendingPathComponent("sessions")) -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil)) ?? []
        return files.contains { f in
            guard f.pathExtension == "json", let d = try? Data(contentsOf: f),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  o["sessionId"] as? String == sessionId, let pid = o["pid"] as? Int32, pid > 1,
                  let started = processStart(pid) else { return false }
            if let ms = o["startedAt"] as? Double, started.timeIntervalSince1970 > ms / 1000 + 60 { return false }
            return true
        }
    }

    /// 进程的启动时间；进程不在或已退出（僵尸进程）时为 nil
    static func processStart(_ pid: Int32) -> Date? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0, Int32(info.kp_proc.p_stat) != SZOMB else { return nil }
        let t = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
    }

    static func fail(_ text: String) -> Error { CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: text]) }

    /// 先挪原会话（文件、同名目录），再挪备份；原会话挪到一半出错就挪回去。open 测试时替换
    static func move(_ p: Paths, sessionId: String, open: (String) -> Bool = { isOpen($0) }) throws {
        let fm = FileManager.default
        guard p.rel != p.newRel else { return }
        guard p.newOriginal.deletingLastPathComponent().lastPathComponent.count <= 200 else { throw fail("文件夹路径过长，Claude Code 无法识别") }
        if EchoRename.isActive(p.original) { throw fail("会话仍在进行，请结束后再移动") }
        if open(sessionId) { throw fail("会话正在 Claude 中打开，请关闭后再移动") }
        let pairs = [(p.original, p.newOriginal), (p.backup, p.newBackup)]
        for (_, to) in pairs where fm.fileExists(atPath: to.path) || fm.fileExists(atPath: to.deletingPathExtension().path) {
            throw fail("新位置已有此会话")
        }
        var done: [(URL, URL)] = []
        do {
            for (from, to) in pairs {
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                for (f, t) in [(from, to), (from.deletingPathExtension(), to.deletingPathExtension())] where fm.fileExists(atPath: f.path) {
                    try fm.moveItem(at: f, to: t)
                    done.append((f, t))
                }
            }
        } catch {
            for (f, t) in done.reversed() { try? fm.moveItem(at: t, to: f) }
            throw error
        }
        // 备份记录改键，下次备份不会再拷一遍
        var r = EchoBackupRecord.load(p.record)
        let oldPrefix = String(p.rel.dropLast(6)) + "/", newPrefix = String(p.newRel.dropLast(6)) + "/"
        var files: [String: EchoFileStamp] = [:]
        for (k, v) in r.files {
            if k == p.rel { files[p.newRel] = v }
            else if k.hasPrefix(oldPrefix) { files[newPrefix + k.dropFirst(oldPrefix.count)] = v }
            else { files[k] = v }
        }
        r.files = files
        try? r.save(p.record)
    }
}

/// 恢复命令：到会话所在的文件夹（挪过的用新文件夹），用 Claude Code 或 Codex 接着这个会话。
/// 右键菜单、移动完的提示框用；网页标题栏的复制按钮在 Web/app.js 里按同样的格式拼
enum EchoResume {
    static func command(_ app: EchoSource, cwd: String, id: String) -> String {
        if cwd.isEmpty { return "\(app.resumeCommand) " + id }
        return "cd '\(cwd.replacingOccurrences(of: "'", with: "'\\''"))' && \(app.resumeCommand) " + id
    }
}

/// 移动记录：备份/<电脑名>/移动记录.json，会话 ID → 挪到的文件夹。会话文件里的工作目录不改，左栏、总览、恢复命令按这里的显示
enum EchoMoved {
    static func url(_ computerDir: URL) -> URL { computerDir.appendingPathComponent("移动记录.json") }

    static func load(_ computerDir: URL) -> [String: String] {
        (try? Data(contentsOf: url(computerDir))).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    static func add(_ moves: [String: String], _ computerDir: URL) throws {
        guard !moves.isEmpty else { return }
        let all = load(computerDir).merging(moves) { _, new in new }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(all).write(to: url(computerDir), options: .atomic)
    }
}

extension EchoMove {
    /// 一批会话挪到 dir：按供应商分发，出错的跳过；挪成的记进移动记录、合集成员换成新路径。返回挪成的和第一个错。
    /// 应用里的移动、目录移动和改名、ech mv 共用
    static func moveSessions(_ list: [EchoSession], to dir: String, codexBackup: Bool = true) -> (done: [EchoSession], error: Error?) {
        let dir = EchoPath.resolve((dir as NSString).expandingTildeInPath)
        var done: [EchoSession] = [], firstError: Error?
        for p in EchoProviders.all {
            let group = list.filter { $0.app == p.source }
            guard !group.isEmpty else { continue }
            if p.caps.canMoveOrigin {
                let r = p.moveOriginSessions(group, to: dir, backupFirst: codexBackup)
                done += r.done
                firstError = firstError ?? r.error
            } else {
                // 不改原库的供应商（如首期只读的 Antigravity）只记回响自己的移动记录
                var moves: [String: String] = [:]
                for s in group where s.computer == EchoPrefs.computerName {
                    moves[s.sessionId] = dir
                    done.append(s)
                }
                if !moves.isEmpty { try? EchoMoved.add(moves, EchoLayout.dir(EchoPrefs.computerDir, p.source)) }
            }
        }
        return (done, firstError)
    }

    /// 移动 Claude 会话文件并同步合集与移动记录
    static func moveClaudeSessions(_ list: [EchoSession], to dir: String) -> (done: [EchoSession], error: Error?) {
        let root = EchoPrefs.backupRoot
        var done: [EchoSession] = [], firstError: Error?, moves: [String: String] = [:], keys: [String: String] = [:]
        for s in list {
            do {
                guard let p = paths(for: s, to: dir) else { throw fail("「\(s.meta.title)」在 \(s.computer) 上，请在该电脑上移动") }
                try move(p, sessionId: s.sessionId)
                moves[s.sessionId] = dir
                keys[EchoCollections.key(s, root: root)] = EchoCollections.key(p.newBackup, root: root)   // 新旧键用同一种写法，不然移动过的会话在合集里就对不上了
                done.append(s)
            } catch { firstError = firstError ?? error }
        }
        try? EchoMoved.add(moves, EchoPrefs.claudeDir)
        if !keys.isEmpty {
            let cols = EchoCollections.load(root)
            let updated = cols.map { c in EchoCollection(id: c.id, title: c.title, members: c.members.map { keys[$0] ?? $0 }, created: c.created) }
            if updated != cols { try? EchoCollections.save(updated, root) }
        }
        return (done, firstError)
    }
}

/// 移动 Codex 的会话：Codex 的会话文件按日期存，所在文件夹记在 ~/.codex/state_5.sqlite 的 threads.cwd，
/// Codex 的侧栏、codex resume 都按它归文件夹。只改这一列，改前把整个数据库备份到回响的支持目录（留最近 10 份）；
/// 会话文件一行不动，回响按移动记录（codex/移动记录.json）显示新文件夹。2 分钟内还在写的、不在本机的不动
enum EchoCodexMove {
    static var db: URL { EchoBackup.codexSource.appendingPathComponent("state_5.sqlite") }
    static var backups: URL { EchoLibrary.supportDir.appendingPathComponent("Codex 数据库备份") }

    /// db、backups、movedDir、original 测试时换成临时的
    /// backupFirst：改之前先备份整个库。目录改名一次要挪好几组时由它自己先备份一次（backupOnce），各组不再各备一份，
    /// 不然同一秒的后一份盖掉前一份，留下的都是改到一半的
    static func move(_ list: [EchoSession], to dir: String, db: URL = db, backups: URL = backups, movedDir: URL = EchoPrefs.codexDir,
                     backupFirst: Bool = true,
                     original: (EchoSession) -> URL? = { EchoRename.originalURL(for: $0) }) -> (done: [EchoSession], error: Error?) {
        guard !list.isEmpty else { return ([], nil) }
        var done: [EchoSession] = [], firstError: Error?
        let ok = list.filter { s in
            guard let o = original(s) else { firstError = firstError ?? EchoMove.fail("「\(s.meta.title)」不在本机，无法移动"); return false }
            if EchoRename.isActive(o) { firstError = firstError ?? EchoMove.fail("「\(s.meta.title)」正在使用，请结束后重试"); return false }
            return true
        }
        guard !ok.isEmpty else { return ([], firstError) }
        do {
            guard FileManager.default.fileExists(atPath: db.path) else { throw EchoMove.fail("找不到 Codex 的会话记录") }
            let conn = try EchoDB(db, create: false)
            if backupFirst { try backup(conn, to: backups) }
            try conn.exec("BEGIN IMMEDIATE")
            var moves: [String: String] = [:]
            do {
                let st = try conn.prepare("UPDATE threads SET cwd = ? WHERE id = ?")
                for s in ok {
                    try st.bind([dir, s.sessionId])
                    _ = try st.step()
                    if conn.changes == 1 { moves[s.sessionId] = dir; done.append(s) }
                    else { firstError = firstError ?? EchoMove.fail("Codex 中没有「\(s.meta.title)」的记录") }
                }
                try conn.exec("COMMIT")
            } catch {
                try? conn.exec("ROLLBACK")
                throw error
            }
            // 库已经改了：移动记录没写成也照实说移了哪些，只是回响里暂时还显示旧文件夹
            do { try EchoMoved.add(moves, movedDir) } catch { firstError = firstError ?? error }
        } catch {
            done = []
            firstError = error
        }
        return (done, firstError)
    }

    /// 一次要挪好几组 Codex 会话之前先备份一次库；库不在时什么都不做（后面挪的时候会报错）
    static func backupOnce(db: URL = db, backups: URL = backups) throws {
        guard FileManager.default.fileExists(atPath: db.path) else { return }
        try backup(try EchoDB(db, create: false), to: backups)
    }

    /// 改之前整份备份：VACUUM INTO 得到一致的副本（还在 WAL 里的也在），文件名带时间，留最近 10 份
    static func backup(_ conn: EchoDB, to dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        // 同一秒里已经备份过一份的，加序号另存，不盖掉前一份
        let stamp = f.string(from: Date())
        var out = dir.appendingPathComponent("state_5-\(stamp).sqlite"), n = 1
        while fm.fileExists(atPath: out.path) { n += 1; out = dir.appendingPathComponent("state_5-\(stamp)-\(n).sqlite") }
        try conn.exec("VACUUM INTO '\(out.path.replacingOccurrences(of: "'", with: "''"))'")
        let all = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "sqlite" }
        for u in all.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).dropFirst(10) { try? fm.removeItem(at: u) }
    }
}

/// 目录改名、挪位置，会话跟过去（需求 需求文档/版本需求/v0.9.0-目录改名后会话跟上.html）。
/// 左栏目录右键「改名」「移动到」「找到新位置」和 ech mv 共用：先出计划（哪些挪、哪些不跟、有没有正在用的会话），再执行
enum EchoDirMove {
    struct Plan {
        var from: String, to: String
        var moveFolder: Bool                          // 同时改名或挪动文件夹本身；false 时只挪会话（文件夹已经在访达里改过了）
        var groups: [String: [EchoSession]] = [:]     // 新路径 → 挪到那里的会话（子文件夹里的对应到新位置的子文件夹）
        var skipped: [EchoSession] = []               // 跟不过去的：只剩备份、在其他电脑上
        var missing: [EchoSession] = []               // 新位置没有对应的子文件夹（只挪会话时）
        var busy: EchoSession?                        // 2 分钟内还在写或正在 Claude 里开着
        var refuse: String?                           // 这次改名、移动不能做的原因（旧路径是软链、碰到了不能动的文件夹）；有它时 run 直接报错
        var memories: [Memory] = []                   // 跟着移动的 Claude 记忆
        var memoryUnsure: [String] = []               // 对不上唯一文件夹的记忆（projects 下的文件夹名），不移动
        var count: Int { groups.values.reduce(0) { $0 + $1.count } }
    }

    /// 一份 Claude 记忆（~/.claude/projects/<文件夹编码>/memory/）移到新路径对应的编码下。内容一行不改
    struct Memory: Equatable {
        var from: URL, to: URL                        // 两边的 memory 文件夹
        var whole: Bool                               // 新位置还没有 memory/：整个移过去
        var files: [String] = []                      // 新位置已有 memory/ 时，只移这些（对方没有的）
        var conflicts: [String] = []                  // 两边都有的同名文件（含 MEMORY.md），不覆盖、不合并，留给用户处理
    }

    /// 移完记忆的结果：移了几份，哪些同名文件没移（旧位置的完整路径）
    struct MemoryResult { var moved = 0; var conflicts: [String] = []; var error: Error? }

    /// 不能改名、移动的文件夹：主目录和它上面的；Claude Code、Codex、回响放数据的地方（~/.claude、~/.codex、备份位置），
    /// 它们里面的和包着它们的都算；资源库。返回原因，能动时是 nil。protected 测试时替换
    static func refusal(from: String, to: String, home: String = NSHomeDirectory(), protected: [String]? = nil) -> String? {
        let providerProtected = EchoProviders.all.flatMap { p in
            p.protectedPaths.map { $0.replacingOccurrences(of: NSHomeDirectory(), with: home) }
        }
        let keep = protected ?? (providerProtected + [home + "/Library", EchoPath.resolve(EchoPrefs.backupRoot.path)])
        func inside(_ a: String, _ b: String) -> Bool { a == b || a.hasPrefix(b + "/") }
        for p in [from, to] {
            if p == "/" || inside(home, p) { return "不能改名或移动主目录和它上面的文件夹" }
            for k in keep where inside(p, k) || inside(k, p) {
                return "「\((k as NSString).abbreviatingWithTildeInPath)」是 AI 应用或回响放数据的地方，它里面的和包着它的文件夹都不能在这里改名或移动"
            }
        }
        return nil
    }

    /// from、to 是访达里的路径。sessions 是全部会话（不管左栏的筛选）。
    /// 新旧路径都按真实路径算（解析软链，/tmp 是 /private/tmp）：Claude Code 按进程的真实工作目录给会话目录起名
    static func plan(from: String, to: String, sessions: [EchoSession], moveFolder: Bool, projects: URL = EchoBackup.source,
                     backupProjects: URL = EchoPrefs.claudeDir.appendingPathComponent("projects")) -> Plan {
        let raws = [from, (from as NSString).standardizingPath]   // 记忆按 Claude Code 当时的路径编码，原样的、整理过的写法都找
        let given = (from as NSString).standardizingPath
        let from = EchoPath.resolve(from), to = EchoPath.resolve((to as NSString).standardizingPath)
        var p = Plan(from: from, to: to, moveFolder: moveFolder)
        let fm = FileManager.default, me = EchoPrefs.computerName
        // 旧路径本身是软链：改它的名字会把它指向的真实文件夹挪走（指向新路径的那种软链由 ech mv 另外处理，只挪会话）
        if moveFolder, (try? fm.destinationOfSymbolicLink(atPath: given)) != nil {
            p.refuse = "\(given) 是指向 \(from) 的软链，改它会把真实的文件夹挪走：要改名请直接写真实的路径"
        }
        p.refuse = p.refuse ?? refusal(from: from, to: to)
        var known = Set<String>()   // 备份里有的本机会话
        func add(_ s: EchoSession, _ orig: URL?) {
            let real = EchoPath.resolve(s.projectPath)
            guard real == from || real.hasPrefix(from + "/") else { return }
            let dest = to + real.dropFirst(from.count)
            // 已经在新位置：旧路径是指向新路径的软链时，新路径下原有的会话。按写法比（去掉 /private），不解析软链：记在软链那个路径下的才要挪
            func plain(_ x: String) -> String { let y = (x as NSString).standardizingPath; return y.hasPrefix("/private/") ? String(y.dropFirst(8)) : y }
            if plain(s.projectPath) == plain(dest) { return }
            guard s.computer == me, let orig else { p.skipped.append(s); return }   // 只剩备份的、在其他电脑上的不跟
            if !moveFolder, !fm.fileExists(atPath: dest) { p.missing.append(s); return }
            p.groups[dest, default: []].append(s)
            if p.busy == nil, EchoRename.isActive(orig) || EchoMove.isOpen(s.sessionId) { p.busy = s }
        }
        for s in sessions {
            if s.computer == me, s.app.writesSessionFile { known.insert(s.sessionId) }
            add(s, EchoRename.originalURL(for: s))
        }
        // 上次备份之后才开的会话备份里还没有：直接看 ~/.claude/projects 里旧路径（和它下面）对应的目录，一起挪、一起查是不是正在用。
        // 目录名是按路径编出来的，子文件夹的接在后面，先按名字开头挑出来，再读会话里记的文件夹核对
        let names = Set((raws + [from]).map { EchoMove.projectDirName($0) })
        for d in (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        where names.contains(where: { d.lastPathComponent == $0 || d.lastPathComponent.hasPrefix($0 + "-") }) {
            for f in (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] where f.pathExtension == "jsonl" {
                let sid = f.deletingPathExtension().lastPathComponent
                guard !known.contains(sid), let meta = try? EchoSessionScan.read(f), !meta.cwd.isEmpty else { continue }
                let s = EchoSession(url: backupProjects.appendingPathComponent(d.lastPathComponent).appendingPathComponent(f.lastPathComponent),
                                    sessionId: sid, computer: me, size: 0, meta: meta)
                add(s, f)
            }
        }
        // 记忆：旧路径没解析软链和解析后的写法都找；子文件夹的记忆按磁盘上的文件夹对回去（移动前看旧路径，只挪会话时看新路径）
        // 新路径按真实路径算编码（standardizingPath 会去掉 /private，和 Claude Code 记的不一样）
        let realTo = EchoPath.real(to)
        let m = memories(raws: raws, real: from, to: realTo, base: moveFolder ? from : realTo, projects: projects)
        p.memories = m.moves; p.memoryUnsure = m.unsure
        return p
    }

    /// 旧路径（及子文件夹）在 projects 下对应的记忆。Claude Code 的文件夹编码会丢信息（a/b-c 和 a/b/c 编出来一样），
    /// 所以每份都要在 base 下对回唯一一个真实的子文件夹，旧路径旁边也没有编码撞上的兄弟文件夹，才移；对不上的放进 unsure
    static func memories(raws: [String], real: String, to: String, base: String, projects: URL) -> (moves: [Memory], unsure: [String]) {
        let fm = FileManager.default
        let encs = Set((raws + [real]).map(EchoMove.projectDirName)).subtracting([EchoMove.projectDirName(to)])
        func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue }
        func kids(_ p: String) -> [String] { ((try? fm.contentsOfDirectory(atPath: p)) ?? []).filter { isDir((p as NSString).appendingPathComponent($0)) } }
        // suffix 是编码里旧路径之后那段（「-子-孙」），找出 base 下哪些子路径编出来正好是它
        func rels(_ dir: String, _ suffix: String, depth: Int) -> [String] {
            if suffix.isEmpty { return [""] }
            guard depth > 0 else { return [] }
            return kids(dir).flatMap { c -> [String] in
                let e = EchoMove.projectDirName("/" + c)
                guard suffix.hasPrefix(e) else { return [] }
                let rest = String(suffix.dropFirst(e.count))
                guard rest.isEmpty || rest.hasPrefix("-") else { return [] }
                return rels((dir as NSString).appendingPathComponent(c), rest, depth: depth - 1).map { "/" + c + $0 }
            }
        }
        // 旧路径旁边编码撞上的兄弟文件夹（旧路径叫 b，旁边有 b-c 时，「…-b-c」也可能是 b-c 的）
        func siblingClash(_ name: String) -> Bool {
            (raws + [real]).contains { p in
                let parent = (p as NSString).deletingLastPathComponent, me = (p as NSString).lastPathComponent
                return kids(parent).contains { c in
                    // 旧路径自己、指向同一个文件夹的软链不算
                    guard c != me, EchoPath.real((parent as NSString).appendingPathComponent(c)) != real else { return false }
                    let e = EchoMove.projectDirName((parent as NSString).appendingPathComponent(c))
                    return name == e || name.hasPrefix(e + "-")
                }
            }
        }
        var moves: [Memory] = [], unsure: [String] = []
        let names = ((try? fm.contentsOfDirectory(atPath: projects.path)) ?? []).sorted()
        for n in names {
            guard let e = encs.first(where: { n == $0 || n.hasPrefix($0 + "-") }) else { continue }
            let src = projects.appendingPathComponent(n).appendingPathComponent("memory")
            let entries = ((try? fm.contentsOfDirectory(atPath: src.path)) ?? []).filter { $0 != ".DS_Store" }.sorted()
            guard isDir(src.path), !entries.isEmpty else { continue }
            let found = Set(rels(base, String(n.dropFirst(e.count)), depth: 8))
            guard found.count == 1, let rel = found.first, !siblingClash(n) else { unsure.append(n); continue }
            let dest = projects.appendingPathComponent(EchoMove.projectDirName(to + rel)).appendingPathComponent("memory")
            guard dest.path != src.path else { continue }
            if !isDir(dest.path) { moves.append(Memory(from: src, to: dest, whole: true, files: entries)); continue }
            let there = Set((try? fm.contentsOfDirectory(atPath: dest.path)) ?? [])
            moves.append(Memory(from: src, to: dest, whole: false, files: entries.filter { !there.contains($0) }, conflicts: entries.filter { there.contains($0) }))
        }
        return (moves, unsure)
    }

    /// 移记忆：新位置没有 memory/ 的整个挪过去；已有的只挪对方没有的文件，同名的留在原处。旧的 memory/ 挪空了就删掉
    static func moveMemories(_ list: [Memory]) -> MemoryResult {
        let fm = FileManager.default
        var r = MemoryResult()
        for m in list {
            do {
                if m.whole, !fm.fileExists(atPath: m.to.path) {
                    try fm.createDirectory(at: m.to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: m.from, to: m.to)
                    r.moved += 1
                    continue
                }
                // 计划之后新位置才有了 memory/：按现在的情况重新分
                let there = Set((try? fm.contentsOfDirectory(atPath: m.to.path)) ?? [])
                var moved = false
                for f in m.files + m.conflicts {
                    let src = m.from.appendingPathComponent(f)
                    if there.contains(f) { r.conflicts.append(src.path); continue }
                    try fm.moveItem(at: src, to: m.to.appendingPathComponent(f))
                    moved = true
                }
                if moved { r.moved += 1 }
                // 挪空了才删旧的 memory/：只删空文件夹（rmdir），列不出来、里面还有东西的都不动
                if let left = try? fm.contentsOfDirectory(atPath: m.from.path), left.allSatisfy({ $0 == ".DS_Store" }) {
                    try? fm.removeItem(at: m.from.appendingPathComponent(".DS_Store"))
                    rmdir(m.from.path)
                }
            } catch {
                r.error = r.error ?? error
            }
        }
        return r
    }

    /// 按计划执行：要挪文件夹的先挪文件夹（有会话正在用、新位置已有同名的整个不动），再把会话挪到新路径下
    static func run(_ p: Plan) throws -> (done: Int, error: Error?, memory: MemoryResult) {
        let fm = FileManager.default
        if let r = p.refuse { throw EchoMove.fail(r) }
        if p.moveFolder {
            if let b = p.busy { throw EchoMove.fail("「\(EchoSession.displayTitle(b.meta.title, id: b.sessionId))」正在使用，请结束后重试") }
            // 新名字已经有了就不动；只改大小写时（不分大小写的盘上新旧是同一个文件夹）照常改
            func fileID(_ path: String) -> NSNumber? { (try? fm.attributesOfItem(atPath: path))?[.systemFileNumber] as? NSNumber }
            if fm.fileExists(atPath: p.to), fileID(p.to) != fileID(p.from) { throw EchoMove.fail("「\((p.to as NSString).lastPathComponent)」已存在") }
            try fm.moveItem(atPath: p.from, toPath: p.to)
        }
        var done = 0, firstError: Error?
        // 要挪动涉及外部数据库的供应商会话：改库前先整份备份一次，各组不再各备一份
        let involvedApps = Set(p.groups.values.flatMap { $0.map(\.app) })
        for app in involvedApps { app.provider.backupOriginDBOnce() }
        for (dest, list) in p.groups.sorted(by: { $0.key < $1.key }) {
            let r = EchoMove.moveSessions(list, to: dest, codexBackup: false)
            done += r.done.count
            firstError = firstError ?? r.error
        }
        // 有会话正在用时记忆不动（它随时可能写记忆）
        let memory = p.busy == nil ? moveMemories(p.memories) : MemoryResult()
        return (done, firstError, memory)
    }

    /// 计划写成一句话：挪几个会话，几个不跟、为什么
    static func describe(_ p: Plan) -> String {
        var out: [String] = []
        if p.count > 0 { out.append("\(p.count) 个会话将移到新位置") }
        let other = p.skipped.filter { $0.computer != EchoPrefs.computerName }.count
        let gone = p.skipped.count - other
        var not: [String] = []
        if gone > 0 { not.append("\(gone) 个仅有备份的会话") }
        if other > 0 { not.append("\(other) 个其他电脑上的会话") }
        if !not.isEmpty { out.append(not.joined(separator: "、") + "不随之移动") }
        if !p.missing.isEmpty { out.append("\(p.missing.count) 个会话在新位置没有对应的子文件夹，不移动") }
        if !p.memories.isEmpty {
            let clash = p.memories.filter { !$0.conflicts.isEmpty }.count
            out.append(p.busy != nil ? "有会话正在使用，\(p.memories.count) 份 Claude 记忆暂不移动"
                       : "\(p.memories.count) 份 Claude 记忆将移到新位置" + (clash > 0 ? "，其中 \(clash) 份在新位置有同名文件，同名的不覆盖" : ""))
        }
        if !p.memoryUnsure.isEmpty { out.append("\(p.memoryUnsure.count) 份 Claude 记忆对应不上唯一的文件夹，不移动") }
        return out.isEmpty ? "此文件夹中没有会话" : out.joined(separator: "；")
    }

    /// 文件夹已不存在时猜它去哪了。moved：同名文件夹在别处（挪走了）；否则是同一位置改了名
    struct Guess: Equatable { var path: String; var moved: Bool }

    /// 先找挪走的：从还在的那一级往下 3 层找同名文件夹，没有再用 Spotlight 在主目录里找，几个同名的取离原位置最近的；
    /// 再找改名的：上一级里名字最像的子文件夹（去掉开头的序号后，中文比共同的字、英文比共同的单词算分，至少 2 分且对上原名的 6 成）。
    /// spotlight 测试时关掉，结果只看临时目录
    static func guess(_ path: String, spotlight: Bool = true) -> Guess? {
        let fm = FileManager.default, name = (path as NSString).lastPathComponent
        func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue }
        // 离原位置多近：共同的上级越多越近
        func near(_ p: String) -> Int { zip(p.split(separator: "/"), path.split(separator: "/")).prefix { $0 == $1 }.count }
        var top = (path as NSString).deletingLastPathComponent
        while !isDir(top), top.count > 1 { top = (top as NSString).deletingLastPathComponent }
        let skip: Set<String> = ["node_modules", "Library", ".git", "build", "dist"]
        var found: [String] = []
        func walk(_ dir: String, _ depth: Int) {
            guard depth > 0, let kids = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for k in kids where !k.hasPrefix(".") && !skip.contains(k) {
                let full = (dir as NSString).appendingPathComponent(k)
                guard isDir(full) else { continue }
                if k == name, full != path { found.append(full) }
                walk(full, depth - 1)
            }
        }
        if top.hasPrefix(NSHomeDirectory() + "/") || !spotlight { walk(top, 3) }
        if found.isEmpty, spotlight { found = spotlightFolders(name).filter { $0 != path && isDir($0) } }
        if let best = found.max(by: { near($0) < near($1) }) { return Guess(path: best, moved: true) }

        let parent = (path as NSString).deletingLastPathComponent
        guard let kids = try? fm.contentsOfDirectory(atPath: parent) else { return nil }
        func core(_ s: String) -> String { s.replacingOccurrences(of: #"^[0-9]+[ .、_-]*"#, with: "", options: .regularExpression).lowercased() }
        func cjk(_ s: String) -> Set<Character> { Set(core(s).filter { $0.unicodeScalars.allSatisfy { $0.value >= 0x3400 && $0.value <= 0x9fff } }) }
        func words(_ s: String) -> Set<String> {
            Set(core(s).split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }).map(String.init).filter { $0.count >= 3 })
        }
        // 至少对上原名的 6 成（「客户项目」只因都有「客户」被猜成了「客户数据清洗」）
        let wc = cjk(name), ww = words(name), full = wc.count + 2 * ww.count
        var best: (String, Int)?
        for k in kids where !k.hasPrefix(".") {
            let path = (parent as NSString).appendingPathComponent(k)
            guard isDir(path) else { continue }
            let n = cjk(k).intersection(wc).count + 2 * words(k).intersection(ww).count
            if n >= 2, Double(n) >= 0.6 * Double(full), n > (best?.1 ?? 0) { best = (path, n) }
        }
        return best.map { Guess(path: $0.0, moved: false) }
    }

    /// Spotlight 按名字找文件夹（主目录里，跳过废纸篓和资源库），最多等 3 秒
    static func spotlightFolders(_ name: String) -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        let q = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        p.arguments = ["-onlyin", NSHomeDirectory(), "kMDItemFSName == \"\(q)\" && kMDItemContentType == \"public.folder\""]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let end = Date(timeIntervalSinceNow: 3)
        while p.isRunning, Date() < end { usleep(50_000) }
        if p.isRunning { p.terminate(); return [] }
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let home = NSHomeDirectory()
        return text.split(separator: "\n").map(String.init).filter { !$0.hasPrefix(home + "/.Trash") && !$0.hasPrefix(home + "/Library/") }
    }
}
