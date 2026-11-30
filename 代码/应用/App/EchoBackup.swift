// 备份：~/.claude/projects → 备份目录/<电脑名>/claude/projects，结构不变。~/.claude 只读。
// 流程见立项方案（需求文档/归档/方案.md）第六节：比大小和修改时间，变了才写；先写到本机暂存目录再挪进备份目录；原文件被删时备份保留。
import Foundation

/// 备份、清理备份、交出前的单个会话备份改的是备份文件夹里的同一批文件：同一时刻只让一个做。
/// 回响和 ech 之间靠文件锁（备份.lock），回响自己的几个线程之间靠进程里的锁；同一个线程里可以套着拿（一次备份里会接着清理）
enum EchoBackupLock {
    private static let gate = NSRecursiveLock()
    nonisolated(unsafe) private static var depth = 0, fd: Int32 = -1

    static func hold<T>(_ body: () throws -> T) rethrows -> T {
        gate.lock()
        defer { gate.unlock() }
        if depth == 0 {
            fd = open(EchoLibrary.supportDir.appendingPathComponent("备份.lock").path, O_CREAT | O_RDWR, 0o644)
            if fd >= 0 { flock(fd, LOCK_EX) }
        }
        depth += 1
        defer {
            depth -= 1
            if depth == 0, fd >= 0 { flock(fd, LOCK_UN); close(fd); fd = -1 }
        }
        return try body()
    }
}

enum EchoBackupRule {
    /// slim：会话文件，瘦身加密钥打码；mask：工具输出存成的文本文件，逐行密钥打码；copy：原样复制
    enum Action: Equatable { case slim, mask, copy, skip }

    /// 工具输出太长时 Claude Code 存成的文件（<会话>/tool-results/ 下面，图片和 PDF 另算）：里面可能有读配置文件读出来的密钥，
    /// 和会话文件里的工具结果一样打码、一样按「工具结果」的期限到期（清理时移到废纸篓）
    static func isToolText(_ rel: String) -> Bool {
        let name = (rel as NSString).lastPathComponent
        return ("/" + rel).contains("/tool-results/") && !isMedia(name) && (name as NSString).pathExtension.lowercased() != "jsonl"
    }

    /// 图片和 PDF（tool-results/pdf-*/ 里的页面截图等）：设置里「图片和文件」是不备份（默认）时跳过，否则照原样复制，到期由清理移到废纸篓
    static let skipExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "pdf"]
    static func isMedia(_ name: String) -> Bool { skipExtensions.contains((name as NSString).pathExtension.lowercased()) }

    /// rel 是相对 projects 的路径
    static func action(for rel: String) -> Action {
        let name = (rel as NSString).lastPathComponent
        if name.hasPrefix(".") { return .skip }
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "jsonl" { return .slim }
        if skipExtensions.contains(ext) { return EchoPrefs.keepMedia == 0 ? .skip : .copy }
        if isToolText(rel) { return EchoPrefs.keepToolResult == 0 ? .skip : .mask }
        return .copy
    }
}

struct EchoFileStamp: Codable, Equatable {
    var size: Int64
    var mtime: Double
}

/// 备份目录/<电脑名>/备份记录.json
struct EchoBackupRecord: Codable {
    var lastSuccess: Date?
    var files: [String: EchoFileStamp] = [:]

    static func load(_ url: URL) -> EchoBackupRecord {
        guard let d = try? Data(contentsOf: url) else { return EchoBackupRecord() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(EchoBackupRecord.self, from: d)) ?? EchoBackupRecord()
    }

    func save(_ url: URL) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try enc.encode(self).write(to: url, options: .atomic)
    }
}

/// 只处理新增的行：会话文件基本只在末尾变长，备份时接着上次处理到的位置，新增的行瘦身后接在备份文件后面（先克隆一份接好，再一步换进去，
/// 和整份重写一样不会让 iCloud 看到写了一半的文件；11-30 实测 iCloud 只传新增的那一块）。
/// 每个备份文件记下：原会话处理到第几个字节（off）、这之前的开头和末尾校验（sig，见 EchoIndex.signature）、当时备份文件多大（out）、
/// 还没等到结果的 git 提交和是不是自动审批的子会话（接着瘦身要用）。记在本机（支持目录/追加记录.json），不进 iCloud；
/// 记录丢了、和备份文件对不上（备份文件大小变了：清理换过占位、别的地方改过）、原会话前面变了的，照旧整份重写
enum EchoAppend {
    struct State: Codable, Equatable { var off: Int64; var sig: String; var out: Int64; var git: [String]?; var guardian: Bool? }
    static var url: URL { EchoLibrary.supportDir.appendingPathComponent("追加记录.json") }

    /// 键是备份文件的路径
    static func load() -> [String: State] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([String: State].self, from: $0) } ?? [:]
    }

    /// 合进磁盘上的记录（nil 是去掉这一个）
    static func merge(_ changes: [String: State?]) {
        guard !changes.isEmpty else { return }
        var all = load()
        for (k, v) in changes { all[k] = v }
        if let d = try? JSONEncoder().encode(all) { try? d.write(to: url, options: .atomic) }
    }

    /// 去掉备份文件已经不在了的（会话删了、移到别的文件夹、备份位置改了）
    static func prune() {
        let all = load(), kept = all.filter { FileManager.default.fileExists(atPath: $0.key) }
        if kept.count != all.count, let d = try? JSONEncoder().encode(kept) { try? d.write(to: url, options: .atomic) }
    }

    /// 能接着上次的处理吗：能的话返回从第几个字节接、接着用的瘦身状态
    static func resume(_ st: State?, source: URL, size: Int64, backup: URL) -> (offset: UInt64, state: EchoSlimState)? {
        guard let st, source.pathExtension == "jsonl", size > st.off,
              let cur = EchoCleanRecord.stamp(backup)?.size, cur == st.out,
              EchoIndex.signature(source, upTo: Int(st.off)) == st.sig else { return nil }
        let state = EchoSlimState()
        state.gitIds = Set((st.git ?? []).map { Array($0.utf8) })
        state.guardian = st.guardian ?? false
        return (UInt64(st.off), state)
    }

    /// 写完以后记什么：原会话处理到的位置停在半行时不记，下次整份重写
    static func after(source: URL, off: Int64, backup: URL, state: EchoSlimState) -> State? {
        guard let sig = EchoIndex.signature(source, upTo: Int(off)),
              let out = EchoCleanRecord.stamp(backup)?.size else { return nil }
        let git = state.gitPending.map { String(decoding: $0, as: UTF8.self) }
        return State(off: off, sig: sig, out: out, git: git.isEmpty ? nil : git, guardian: state.guardian ? true : nil)
    }
}

struct EchoBackupResult {
    var copied = 0, skipped = 0, total = 0
    var appended = 0   // 写了的里面只处理新增的行的
    var bytesIn: Int64 = 0, bytesOut: Int64 = 0
    var failures: [(path: String, message: String)] = []
    var seconds: Double = 0
}

/// 备份日志：备份目录/<电脑名>/备份日志.jsonl，每次备份每个应用追加一行，清理、自动删除也各记一行（同一次用同一个时间）。
/// 总览的「备份」卡片按天汇总它。只追加，不改已有的行
enum EchoBackupLog {
    static func url(_ computerDir: URL) -> URL { computerDir.appendingPathComponent("备份日志.jsonl") }

    /// 每行带上回响的版本（ver）和升级转换做到第几步（step）：几台电脑的备份日志都在备份文件夹里，看各台升到哪了、转换能不能删就看它
    static func append(_ computerDir: URL, _ entries: [[String: Any]]) {
        guard !entries.isEmpty else { return }
        var data = Data()
        for var e in entries {
            e["ver"] = EchoCLI.appVersion ?? "开发版"
            e["step"] = EchoPrefs.migrated
            guard let d = try? JSONSerialization.data(withJSONObject: e, options: [.sortedKeys, .withoutEscapingSlashes]) else { continue }
            data.append(d); data.append(0x0A)
        }
        let u = url(computerDir)
        try? FileManager.default.createDirectory(at: computerDir, withIntermediateDirectories: true)
        if let h = try? FileHandle(forWritingTo: u) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
        } else {
            try? data.write(to: u)
        }
    }

    static func load(_ computerDir: URL) -> [[String: Any]] {
        var out: [[String: Any]] = []
        try? EchoLines.each(url(computerDir)) { line in
            if let d = (try? JSONSerialization.jsonObject(with: Data(buffer: EchoLines.trim(line)))) as? [String: Any] { out.append(d) }
        }
        return out
    }

    /// 一个应用这次备份的记录
    static func entry(_ t: String, _ app: EchoSource, _ r: EchoBackupResult) -> [String: Any] {
        ["t": t, "app": app.rawValue, "files": r.total, "written": r.copied, "appended": r.appended, "failed": r.failures.count,
         "in": r.bytesIn, "out": r.bytesOut, "sec": (r.seconds * 10).rounded() / 10]
    }
}

enum EchoBackup {
    static var source: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/projects") }
    static var codexSource: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex") }

    /// 要备份的一个文件：rel 是备份记录里的键（相对源目录），out 是写到备份文件夹里的相对路径
    struct Item { var rel: String; var url: URL; var out: String; var stamp: EchoFileStamp; var action: EchoBackupRule.Action }
    private static let statKeys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
    private static func stamp(_ url: URL) -> EchoFileStamp? {
        guard let v = try? url.resourceValues(forKeys: Set(statKeys)), v.isRegularFile == true else { return nil }
        return EchoFileStamp(size: Int64(v.fileSize ?? 0), mtime: v.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }

    /// Claude：~/.claude/projects 下的文件照原结构放进 projects/
    static func claudeItems(_ source: URL) throws -> [Item] {
        guard let en = FileManager.default.enumerator(at: source, includingPropertiesForKeys: statKeys) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: source.path])
        }
        let base = source.standardizedFileURL.path + "/"
        var out: [Item] = []
        for case let url as URL in en {
            guard let st = stamp(url) else { continue }
            let rel = String(url.standardizedFileURL.path.dropFirst(base.count))
            let action = EchoBackupRule.action(for: rel)
            guard action != .skip else { continue }
            out.append(Item(rel: rel, url: url, out: "projects/" + rel, stamp: st, action: action))
        }
        return out
    }

    /// Codex：sessions/年/月/日/ 和 archived_sessions/ 下的 rollout-*.jsonl（或 Codex 压过的 .jsonl.zst），解压后都放进
    /// sessions/年/月/日/rollout-….jsonl（日期取文件名里的），压缩、归档前后写到同一处，不出两份；另外原样复制 session_index.jsonl（会话名）
    /// 会话文件本身（Claude 项目目录下的 <会话>.jsonl、Codex 的 rollout 文件）里既没有你的消息、也没有 AI 回复。子代理和其他文件不判断
    static func isEmptySession(_ f: Item) -> Bool {
        let parts = f.rel.split(separator: "/")
        if f.out.hasPrefix("sessions/") { return (try? EchoSessionScan.readCodex(f.url))?.empty == true }
        guard parts.count == 2, f.rel.hasSuffix(".jsonl") else { return false }
        return (try? EchoSessionScan.read(f.url))?.empty == true
    }

    /// 上次备份之后又有新内容、还没备份的本机会话：原会话的大小或修改时间和备份记录对不上的（新开的也算，空会话不算）。
    /// ech 用它提示「先 ech backup」。只看大小和修改时间；空会话不进备份记录，所以只有记录里没有的小文件才读一遍判断是不是空的
    /// （备份过的一定不空，大文件不可能空），每条查询命令都要跑，不能去读正在聊的大会话；子代理和其他文件不看
    static func pending(_ sources: [(EchoSource, URL)] = EchoPrefs.enabledSources, claude: URL = source, codex: URL = codexSource) -> [(sid: String, changed: Date)] {
        var out: [(sid: String, changed: Date)] = []
        for (src, dir) in sources {
            let record = EchoBackupRecord.load(dir.appendingPathComponent("备份记录.json"))
            let items = src == .claude ? ((try? claudeItems(claude)) ?? []) : codexItems(codex)
            for f in items where f.action == .slim && record.files[f.rel] != f.stamp {
                let isSession = src == .claude ? f.rel.split(separator: "/").count == 2 : f.out.hasPrefix("sessions/")
                guard isSession else { continue }
                if record.files[f.rel] == nil, f.stamp.size < 1 << 20, isEmptySession(f) { continue }
                out.append((EchoCLI.sessionID(f.out), Date(timeIntervalSince1970: f.stamp.mtime)))
            }
        }
        return out
    }

    static func codexItems(_ source: URL) -> [Item] {
        let fm = FileManager.default
        var out: [Item] = [], seen = Set<String>()
        let base = source.standardizedFileURL.path + "/"
        for dir in ["sessions", "archived_sessions"] {
            let en = fm.enumerator(at: source.appendingPathComponent(dir), includingPropertiesForKeys: statKeys, options: .skipsHiddenFiles)
            for case let url as URL in en?.allObjects ?? [] {
                var name = url.lastPathComponent
                if name.hasSuffix(".zst") { name = String(name.dropLast(4)) }
                guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl"), let st = stamp(url) else { continue }
                let d = name.dropFirst("rollout-".count).prefix(10).split(separator: "-")   // 2026-11-02
                guard d.count == 3 else { continue }
                let outRel = "sessions/\(d[0])/\(d[1])/\(d[2])/" + name
                guard seen.insert(outRel).inserted else { continue }   // 归档里和 sessions 里各有一份时只备份一次
                out.append(Item(rel: String(url.standardizedFileURL.path.dropFirst(base.count)), url: url, out: outRel, stamp: st, action: .slim))
            }
        }
        let index = source.appendingPathComponent("session_index.jsonl")
        if let st = stamp(index) { out.append(Item(rel: "session_index.jsonl", url: index, out: "session_index.jsonl", stamp: st, action: .copy)) }
        return out
    }

    /// computerDir 是这个应用的备份文件夹（备份/<电脑名>/claude/ 或 codex/）。同步执行，放在后台线程调用。progress(已处理, 总数)
    static func run(items todo: [Item], computerDir: URL, policy: EchoPolicy = EchoPolicy(), progress: (Int, Int) -> Void = { _, _ in }) throws -> EchoBackupResult {
        try EchoBackupLock.hold { try locked(items: todo, computerDir: computerDir, policy: policy, progress: progress) }
    }

    private static func locked(items todo: [Item], computerDir: URL, policy: EchoPolicy, progress: (Int, Int) -> Void) throws -> EchoBackupResult {
        let t0 = Date()
        let fm = FileManager.default
        let dest = computerDir
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        let recordURL = computerDir.appendingPathComponent("备份记录.json")
        let record = EchoBackupRecord.load(recordURL)
        var written: [String: EchoFileStamp] = [:]   // 这次备份了哪些文件：存的时候合进磁盘上最新的备份记录，不拿开头读的那份整个盖回去（期间删除、移动会改它）
        let tails = EchoAppend.load(), cleanBefore = EchoCleanRecord.load()
        var tailChanges: [String: EchoAppend.State?] = [:]
        func save(success: Bool) throws {
            var now = EchoBackupRecord.load(recordURL)
            for (k, v) in written { now.files[k] = v }
            if success { now.lastSuccess = Date() }
            try now.save(recordURL)
            // 备份记录存好再存追加记录：中途退出时追加记录只会旧，旧的和备份文件大小对不上，下次整份重写
            EchoAppend.merge(tailChanges)
            tailChanges = [:]
        }
        var result = EchoBackupResult()
        result.total = todo.count

        let staging = try makeStaging()
        defer { try? fm.removeItem(at: staging) }

        // 2. 和备份记录比，变了才写。多个文件同时写（大的先排），备份记录、计数、进度用锁护着
        let lock = NSLock()
        var sinceSave = 0, processed = 0
        var cleanEntries: [String: EchoCleanRecord.Entry] = [:]
        let order = todo.indices.sorted { todo[$0].stamp.size > todo[$1].stamp.size }
        DispatchQueue.concurrentPerform(iterations: order.count) { k in
            let f = todo[order[k]]
            let out = dest.appendingPathComponent(f.out)
            defer {
                lock.lock()
                processed += 1
                progress(processed, todo.count)
                lock.unlock()
            }
            lock.lock()
            let same = record.files[f.rel] == f.stamp
            lock.unlock()
            if same, fm.fileExists(atPath: out.path) {
                lock.lock(); result.skipped += 1; lock.unlock()
                return
            }
            // 空会话（没有你的消息也没有 AI 回复，比如只敲了一条 /resume）不备份，也不记进备份记录：以后有了内容文件一变就照常备份
            if isEmptySession(f) {
                lock.lock(); result.skipped += 1; lock.unlock()
                return
            }
            do {
                try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                // 先写到本机暂存目录，写完再一步挪进备份目录（place）
                let tmp = staging.appendingPathComponent(UUID().uuidString + ".echo-tmp")
                var bytesIn = f.stamp.size, bytesOut = f.stamp.size
                var stats: EchoSlim.Stats?, tail: EchoAppend.State?, appended = false, oldClean: EchoCleanRecord.Entry?
                if f.action == .slim {
                    // 接得上就先克隆备份文件（同一块盘上不占空间、一瞬间），把新增的行接在后面；克隆不了（备份在别的盘上）就整份重写
                    let r = EchoAppend.resume(tails[out.path], source: f.url, size: f.stamp.size, backup: out)
                    let resumed = r != nil && clonefile(out.path, tmp.path, 0) == 0
                    if !resumed { try? fm.removeItem(at: tmp) }
                    if resumed, let o = cleanBefore[out.path], o.stamp == EchoCleanRecord.stamp(out) { oldClean = o }
                    let state = resumed ? r!.state : EchoSlimState(), off = resumed ? r!.offset : 0
                    let s = try EchoSlim.slimFile(f.url, to: tmp, policy: policy, from: off, state: state)
                    bytesIn = Int64(s.bytesIn); bytesOut = Int64(s.bytesOut); stats = s; appended = resumed
                    tail = EchoAppend.after(source: f.url, off: Int64(off) + Int64(s.bytesIn), backup: tmp, state: state)
                } else if f.action == .mask {
                    try EchoSecrets.maskFile(f.url, to: tmp)
                    // 修改时间照原文件的：清理按它算这份工具输出哪天到期
                    try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: f.stamp.mtime)], ofItemAtPath: tmp.path)
                    bytesOut = Int64((try? tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int(f.stamp.size))
                } else {
                    try fm.copyItem(at: f.url, to: tmp)
                }
                try place(tmp, at: out)
                // 接着写的：清理记录接着上次的（期限没改、上次记的就是接之前的这份），最早到期取两者早的；接不上的不记，下次清理时整个看一遍
                var entry = stats.flatMap { EchoCleanRecord.entry(for: out, policy: policy, stats: $0) }
                if appended, var e = entry { if let o = oldClean, o.policy == e.policy { e.next = min(e.next, o.next); entry = e } else { entry = nil } }
                lock.lock()
                result.bytesIn += bytesIn
                result.bytesOut += bytesOut
                written[f.rel] = f.stamp
                if let entry { cleanEntries[out.path] = entry }
                if f.action == .slim { tailChanges[out.path] = .some(tail) }
                if appended { result.appended += 1 }
                result.copied += 1
                sinceSave += 1
                if sinceSave >= 50 {   // 中途退出也不用全部重来
                    try? save(success: false)
                    sinceSave = 0
                }
                lock.unlock()
            } catch {
                lock.lock(); result.failures.append((f.rel, error.localizedDescription)); lock.unlock()
            }
        }
        EchoCleanRecord.merge(cleanEntries)
        progress(todo.count, todo.count)
        try save(success: result.failures.isEmpty)
        EchoAppend.prune()
        result.seconds = Date().timeIntervalSince(t0)
        return result
    }

    /// 把暂存目录里写好的文件一步挪到 out（覆盖）：iCloud 只看到写好的文件，不会同步到写了一半的，
    /// 也不会给以「.」开头的临时文件打隐藏标记（11-21 几个会话就这样从列表里消失过）
    static func place(_ tmp: URL, at out: URL) throws {
        let fm = FileManager.default
        if rename(tmp.path, out.path) != 0 {
            // 暂存目录和备份目录不在同一块盘上（改名挪不过去）：在备份目录旁边写一份再改名
            let near = out.deletingLastPathComponent().appendingPathComponent(".\(out.lastPathComponent).echo-tmp")
            try? fm.removeItem(at: near)
            defer { try? fm.removeItem(at: tmp) }
            try fm.copyItem(at: tmp, to: near)
            guard rename(near.path, out.path) == 0 else {
                let msg = String(cString: strerror(errno))
                try? fm.removeItem(at: near)
                throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: msg])
            }
        }
        // 万一还带着隐藏标记（走了上面的退路），清掉
        var visible = URLResourceValues()
        visible.isHidden = false
        var o = out
        try? o.setResourceValues(visible)
    }

    /// 本机暂存目录 ~/Library/Application Support/回响/暂存/<这次>/，只清自己的；中途退出留下的，过一天再清
    static func makeStaging() throws -> URL {
        let fm = FileManager.default
        let stagingRoot = EchoLibrary.supportDir.appendingPathComponent("暂存")
        for old in (try? fm.contentsOfDirectory(at: stagingRoot, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let d = try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, Date().timeIntervalSince(d) > 86400 { try? fm.removeItem(at: old) }
        }
        let staging = stagingRoot.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        return staging
    }

    /// Claude Code 会按 cleanupPeriodDays 删旧会话（默认 30 天）。返回 nil 表示已设成很长，不用提醒
    static func cleanupDays() -> Int? {
        let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/settings.json")
        let d = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let days = (d?["cleanupPeriodDays"] as? NSNumber)?.intValue ?? 30
        return days >= 3650 ? nil : days
    }
}
