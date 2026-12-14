// Codex 供应商适配器：收口 Codex 的能力声明、路径、扫描、解析、统计、删除、自动清理与移动逻辑。
import Foundation

struct EchoCodexProvider: EchoProvider {
    let source: EchoSource = .codex

    let display = EchoProviderDisplay(
        title: "Codex",
        icon: "app-codex.svg",
        colorLight: "#6E8BCC",
        colorDark: "#6E87CB"
    )

    let caps = EchoProviderCaps(
        canRename: false,
        canSyncLocal: true,
        canHandoff: false,
        canMoveOrigin: true,
        canDeleteOrigin: true,
        canAutoCleanOrigin: true,
        writesSessionFile: false,
        hasExternalIndex: true,
        hasCleanupSetting: false,
        supportsSharedIndex: false,
        shortIDLength: 13,
        envSessionIDKey: "CODEX_THREAD_ID"
    )

    var origin: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex") }
    var protectedPaths: [String] { [NSHomeDirectory() + "/.codex"] }
    var sessionsFolder: String { "sessions" }
    var resumeCommand: String { "codex resume" }
    var isInstalled: Bool { FileManager.default.fileExists(atPath: origin.appendingPathComponent("sessions").path) }
    var skillDir: URL? {
        FileManager.default.fileExists(atPath: origin.path) ? origin.appendingPathComponent("skills/ech") : nil
    }
    var backupPrefKey: String { "backupCodex" }
    var autoDeletePrefKey: String? { "autoDeleteCodex" }
    var autoDeleteDaysPrefKey: String? { "autoDeleteCodexDays" }

    func items(from root: URL?) throws -> [EchoBackup.Item] {
        EchoBackup.codexItems(root ?? origin)
    }

    func isSession(_ item: EchoBackup.Item) -> Bool {
        item.out.hasPrefix("sessions/")
    }

    func scanBackupFiles(root: URL) -> [(url: URL, stamp: EchoFileStamp)] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let en = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
        var out: [(url: URL, stamp: EchoFileStamp)] = []
        for case let f as URL in en?.allObjects ?? [] where f.pathExtension == "jsonl" {
            guard let v = try? f.resourceValues(forKeys: Set(keys)) else { continue }
            out.append((f, EchoFileStamp(size: Int64(v.fileSize ?? 0), mtime: v.contentModificationDate?.timeIntervalSince1970 ?? 0)))
        }
        return out
    }

    func sessionID(from url: URL) -> String {
        var u = url
        if u.pathExtension == "zst" { u = u.deletingPathExtension() }
        let name = u.deletingPathExtension().lastPathComponent
        return name.hasPrefix("rollout-") ? String(name.suffix(36)) : name
    }

    func originalURL(for session: EchoSession) -> URL? {
        let fm = FileManager.default
        let name = session.url.lastPathComponent
        let day = session.url.deletingLastPathComponent().pathComponents.suffix(3).joined(separator: "/")
        return ["sessions/\(day)/\(name)", "sessions/\(day)/\(name).zst", "archived_sessions/\(name)", "archived_sessions/\(name).zst"]
            .map { origin.appendingPathComponent($0) }.first { fm.fileExists(atPath: $0.path) }
    }

    func findOriginSession(id: String) -> URL? {
        EchoCodexRestore.existing(id, origin: origin)
    }

    func loadTitles(appDir: URL) -> [String: String] {
        EchoSessionScan.codexTitles(appDir)
    }

    func readMeta(_ url: URL) throws -> EchoSessionMeta {
        try EchoSessionScan.readCodex(url)
    }

    func isOwnFile(_ url: URL) throws -> Bool {
        try EchoExport.isCodexFile(url)
    }

    func firstUserText(_ url: URL) -> String? {
        EchoExport.claudeCodexFirstUserText(url)
    }

    func parseConversation(_ url: URL, computer: String) throws -> EchoTranscript {
        try EchoExport.codexConversation(url, computer: computer)
    }

    func readStats(_ url: URL, skip: Set<String>) throws -> (days: [String: EchoDayStat], ids: Set<String>) {
        try EchoStats.readCodex(url, skip: skip)
    }

    func storageKind(_ line: UnsafeBufferPointer<UInt8>) -> (EchoStorage.Kind, isMessage: Bool) {
        EchoStorage.codexKind(line)
    }

    func originStorage() -> (sessions: Int, bytes: Int64)? {
        EchoStorage.codex(origin)
    }

    func countGoneOriginSessions(in record: EchoBackupRecord) -> Int {
        let fm = FileManager.default
        var alive: [String: Bool] = [:]
        for k in record.files.keys where k.contains("rollout-") {
            let name = (k as NSString).lastPathComponent.replacingOccurrences(of: ".zst", with: "")
            alive[name] = (alive[name] ?? false) || fm.fileExists(atPath: origin.appendingPathComponent(k).path)
        }
        return alive.values.filter { !$0 }.count
    }

    func deletePaths(for session: EchoSession, original: URL?, isMine: Bool) -> EchoDelete.Paths {
        let codexDir = session.url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let rel = original.map { String($0.standardizedFileURL.path.dropFirst(origin.standardizedFileURL.path.count + 1)) } ?? session.url.lastPathComponent
        return EchoDelete.Paths(original: original, backup: session.url, record: isMine ? codexDir.appendingPathComponent("备份记录.json") : nil, rel: rel)
    }

    func autoDeleteCandidates(appDir: URL, days: Int) -> [EchoAutoDelete.Candidate] {
        EchoAutoDelete.codexCandidates(source: origin, dir: appDir, days: days)
    }

    func autoDeleteIfOn(appDir: URL) -> (count: Int, bytes: Int64)? {
        EchoBackupJob.autoDeleteCodexIfOn(appDir)
    }

    func moveOriginSessions(_ list: [EchoSession], to dir: String, backupFirst: Bool) -> (done: [EchoSession], error: Error?) {
        EchoCodexMove.move(list, to: dir, backupFirst: backupFirst)
    }

    func backupOriginDBOnce() {
        try? EchoCodexMove.backupOnce()
    }
}

/// 移动 Codex 的会话：Codex 的会话文件按日期存，所在文件夹记在 ~/.codex/state_5.sqlite 的 threads.cwd，
/// Codex 的侧栏、codex resume 都按它归文件夹。只改这一列，改前把整个数据库备份到回响的支持目录（留最近 10 份）；
/// 会话文件一行不动，回响按移动记录（codex/移动记录.json）显示新文件夹。2 分钟内还在写的、不在本机的不动
enum EchoCodexMove {
    static var db: URL { EchoBackup.codexSource.appendingPathComponent("state_5.sqlite") }
    static var backups: URL { EchoLibrary.supportDir.appendingPathComponent("Codex 数据库备份") }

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
            do { try EchoMoved.add(moves, movedDir) } catch { firstError = firstError ?? error }
        } catch {
            done = []
            firstError = error
        }
        return (done, firstError)
    }

    static func backupOnce(db: URL = db, backups: URL = backups) throws {
        guard FileManager.default.fileExists(atPath: db.path) else { return }
        try backup(try EchoDB(db, create: false), to: backups)
    }

    /// 清理或删除本机 Codex 会话时，同步从 ~/.codex/state_5.sqlite 的 threads 表移除对应行（改前先备份数据库），避免 Codex 侧栏点击已清理条目报错
    @discardableResult
    static func removeThreads(_ ids: [String], db: URL = db, backups: URL = backups) throws -> Int {
        let unique = Array(Set(ids.filter { !$0.isEmpty }))
        guard !unique.isEmpty, FileManager.default.fileExists(atPath: db.path) else { return 0 }
        let conn = try EchoDB(db, create: false)
        var matched: [String] = []
        do {
            let check = try conn.prepare("SELECT 1 FROM threads WHERE id = ? LIMIT 1")
            for id in unique {
                try check.bind([id])
                if try check.step() { matched.append(id) }
            }
        }
        guard !matched.isEmpty else { return 0 }
        try backup(conn, to: backups)
        try conn.exec("BEGIN IMMEDIATE")
        var deleted = 0
        do {
            let st = try conn.prepare("DELETE FROM threads WHERE id = ?")
            for id in matched {
                try st.bind([id])
                _ = try st.step()
                deleted += conn.changes
            }
            try conn.exec("COMMIT")
        } catch {
            try? conn.exec("ROLLBACK")
            throw error
        }
        return deleted
    }

    static func backup(_ conn: EchoDB, to dir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: Date())
        var out = dir.appendingPathComponent("state_5-\(stamp).sqlite"), n = 1
        while fm.fileExists(atPath: out.path) { n += 1; out = dir.appendingPathComponent("state_5-\(stamp)-\(n).sqlite") }
        try conn.exec("VACUUM INTO '\(out.path.replacingOccurrences(of: "'", with: "''"))'")
        let all = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "sqlite" }
        for u in all.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }).dropFirst(10) { try? fm.removeItem(at: u) }
    }
}

/// 恢复 Codex 会话：把回响备份里的 rollout-*.jsonl 写回 ~/.codex/sessions/YYYY/MM/DD/，
/// 兼容旧版瘦身把 session_meta.payload.base_instructions 压成字符串的备份（恢复时还原成 {"text":"..."} 对象）；
/// 若本机 ~/.codex/state_5.sqlite 里有这个会话的记录，先备份数据库再更新 rollout_path、cwd 与 archived = 0。
enum EchoCodexRestore {
    private static let kPayload = RawJSON.quoted("payload"), kId = RawJSON.quoted("id")
    private static let kTimestamp = RawJSON.quoted("timestamp"), kRole = RawJSON.quoted("role")

    /// 本机 ~/.codex 下有没有这个会话（sessions 或 archived_sessions，支持 .jsonl 和 .jsonl.zst）
    static func existing(_ id: String, origin: URL = EchoBackup.codexSource) -> URL? {
        let fm = FileManager.default
        for sub in ["sessions", "archived_sessions"] {
            let root = origin.appendingPathComponent(sub)
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { continue }
            for case let u as URL in en {
                let name = u.lastPathComponent
                if name.hasSuffix(id + ".jsonl") || name.hasSuffix(id + ".jsonl.zst") { return u }
            }
        }
        return nil
    }

    /// 提取 Codex 会话里的对话消息标识（user/assistant 消息，不含系统说明与工具记录）：优先 payload.id，兜底 timestamp|role
    static func messageIDs(_ url: URL) throws -> Set<String> {
        var ids = Set<String>()
        try EchoLines.each(url) { line in
            let b = EchoLines.trim(line)
            guard EchoStorage.codexKind(b).isMessage, let j = RawJSON.parse(b), let p = j[kPayload] else { return }
            if let raw = p[kId]?.stringRaw, let id = EchoSlim.decode(raw), !id.isEmpty {
                ids.insert("id:" + id)
            } else if let tsRaw = j[kTimestamp]?.stringRaw, let ts = EchoSlim.decode(tsRaw), !ts.isEmpty,
                      let rRaw = p[kRole]?.stringRaw, let role = EchoSlim.decode(rRaw) {
                ids.insert("ts:\(ts)|\(role)")
            }
        }
        return ids
    }

    /// 计算写回本机 sessions/YYYY/MM/DD/<name>.jsonl 的目标路径
    static func targetURL(for src: URL, origin: URL, now: Date = Date()) -> URL {
        var name = src.lastPathComponent
        if name.hasSuffix(".zst") { name = String(name.dropLast(4)) }
        if name.hasPrefix("rollout-") {
            let d = name.dropFirst("rollout-".count).prefix(10).split(separator: "-")
            if d.count == 3, d[0].count == 4, d[1].count == 2, d[2].count == 2 {
                return origin.appendingPathComponent("sessions/\(d[0])/\(d[1])/\(d[2])/\(name)")
            }
        }
        let comps = src.deletingLastPathComponent().pathComponents
        if comps.count >= 3 {
            let tail = Array(comps.suffix(3))
            if tail[0].count == 4, tail[1].count == 2, tail[2].count == 2, tail.allSatisfy({ $0.allSatisfy(\.isNumber) }) {
                return origin.appendingPathComponent("sessions/\(tail[0])/\(tail[1])/\(tail[2])/\(name)")
            }
        }
        let f = DateFormatter(); f.dateFormat = "yyyy/MM/dd"; f.locale = Locale(identifier: "en_US_POSIX")
        return origin.appendingPathComponent("sessions/\(f.string(from: now))/\(name)")
    }

    /// 写到目标旁的临时隐藏文件（以「.」开头，Codex 不认）：第一行按需修补 base_instructions 对象和 cwd，其余行原样流式写出并核对字节数
    private static func stage(_ src: URL, beside dest: URL, id: String, cwd: String?) throws -> URL {
        let fm = FileManager.default
        let dir = dest.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".\(id).jsonl.echo-tmp")
        try? fm.removeItem(at: tmp)
        let srcSize = (try fm.attributesOfItem(atPath: src.path)[.size] as? Int64) ?? 0
        guard fm.createFile(atPath: tmp.path, contents: nil) else {
            throw EchoRestore.Fail(errorDescription: "无法创建临时文件，请检查目录权限")
        }
        var lineIndex = 0, firstOld = 0, firstNew = 0
        var written: Int64 = 0
        do {
            let fh = try FileHandle(forWritingTo: tmp)
            var closed = false
            defer { if !closed { try? fh.close() } }
            var buf = [UInt8]()
            buf.reserveCapacity(256 << 10)
            func flush() throws {
                guard !buf.isEmpty else { return }
                try fh.write(contentsOf: buf)
                written += Int64(buf.count)
                buf.removeAll(keepingCapacity: true)
            }
            try EchoLines.each(src) { line in
                if lineIndex == 0 {
                    firstOld = line.count
                    if let fixed = EchoSlim.fixCodexMetaLine(line, cwd: cwd) {
                        buf.append(contentsOf: fixed)
                        buf.append(0x0A)
                        firstNew = fixed.count + 1
                    } else {
                        buf.append(contentsOf: line)
                        firstNew = line.count
                    }
                } else {
                    buf.append(contentsOf: line)
                }
                lineIndex += 1
                if buf.count >= 256 << 10 { try flush() }
            }
            try flush()
            try fh.close()
            closed = true
            let outSize = (try fm.attributesOfItem(atPath: tmp.path)[.size] as? Int64) ?? 0
            let expected = src.pathExtension == "zst" ? nil : (srcSize - Int64(firstOld) + Int64(firstNew))
            guard lineIndex > 0, outSize > 0, outSize == written, expected == nil || outSize == expected else {
                throw EchoRestore.Fail(errorDescription: "复制会话没有完成，请重试")
            }
            return tmp
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// 本机 state_5.sqlite 里已有这个会话记录时，先备份数据库再同步 rollout_path、cwd（可选）和 archived = 0；没有记录时不改库
    static func syncDB(sessionId: String, rolloutPath: String, cwd: String?, db: URL, backups: URL) throws {
        guard FileManager.default.fileExists(atPath: db.path) else { return }
        let conn = try EchoDB(db, create: false)
        var exists = false
        try conn.rows("SELECT 1 FROM threads WHERE id = ? LIMIT 1", [sessionId]) { _ in exists = true }
        guard exists else { return }
        try EchoCodexMove.backup(conn, to: backups)
        try conn.exec("BEGIN IMMEDIATE")
        do {
            if let cwd, !cwd.isEmpty {
                let st = try conn.prepare("UPDATE threads SET rollout_path = ?, cwd = ?, archived = 0 WHERE id = ?")
                try st.bind([rolloutPath, cwd, sessionId])
                _ = try st.step()
            } else {
                let st = try conn.prepare("UPDATE threads SET rollout_path = ?, archived = 0 WHERE id = ?")
                try st.bind([rolloutPath, sessionId])
                _ = try st.step()
            }
            try conn.exec("COMMIT")
        } catch {
            try? conn.exec("ROLLBACK")
            throw error
        }
    }

    /// 新写回本机：写入 ~/.codex/sessions/YYYY/MM/DD/<name>.jsonl，刷新修改时间，同步 state_5.sqlite（若有记录）并记移动记录
    @discardableResult
    static func restore(_ s: EchoSession, from: URL? = nil, to dir: String,
                        origin: URL = EchoBackup.codexSource, db: URL? = nil, backups: URL = EchoCodexMove.backups,
                        codexDir: URL = EchoPrefs.codexDir, now: Date = Date()) throws -> URL {
        if let u = existing(s.sessionId, origin: origin) {
            throw EchoRestore.Fail(errorDescription: "本机已有此会话（\(u.lastPathComponent)），不再新写一份")
        }
        let fm = FileManager.default
        let dir = EchoPath.resolve(dir)
        let src = from ?? s.url
        let dest = targetURL(for: src, origin: origin, now: now)
        let tmp = try stage(src, beside: dest, id: s.sessionId, cwd: dir)
        do {
            try fm.moveItem(at: tmp, to: dest)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: dest.path)
        try syncDB(sessionId: s.sessionId, rolloutPath: dest.path, cwd: dir, db: db ?? origin.appendingPathComponent("state_5.sqlite"), backups: backups)
        try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
        try EchoMoved.add([s.sessionId: dir], codexDir)
        return dest
    }

    /// 用备份替换本机已有的 Codex 会话（支持原文件为 .jsonl / .jsonl.zst / archived_sessions）；原文件移到废纸篓
    @discardableResult
    static func replace(_ s: EchoSession, from: URL? = nil, local: URL,
                        origin: URL = EchoBackup.codexSource, db: URL? = nil, backups: URL = EchoCodexMove.backups,
                        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
                        now: Date = Date()) throws -> URL {
        if EchoRename.isActive(local) { throw EchoRestore.Fail(errorDescription: "此会话 2 分钟内还有写入，请稍后再恢复") }
        let fm = FileManager.default
        let src = from ?? s.url
        let sessionsRoot = origin.appendingPathComponent("sessions").standardizedFileURL.path + "/"
        let localStd = local.standardizedFileURL.path
        let dest = (localStd.hasPrefix(sessionsRoot) && local.pathExtension == "jsonl") ? local : targetURL(for: src, origin: origin, now: now)
        let tmp = try stage(src, beside: dest, id: s.sessionId, cwd: nil)
        do {
            try trash(local)
            if dest.standardizedFileURL != local.standardizedFileURL, fm.fileExists(atPath: dest.path) { try trash(dest) }
            try fm.moveItem(at: tmp, to: dest)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: dest.path)
        try syncDB(sessionId: s.sessionId, rolloutPath: dest.path, cwd: nil, db: db ?? origin.appendingPathComponent("state_5.sqlite"), backups: backups)
        return dest
    }
}
