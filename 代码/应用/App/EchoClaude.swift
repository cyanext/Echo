// Claude Code 供应商适配器：收口 Claude Code 的能力声明、路径、扫描、解析、统计、删除、自动清理与移动逻辑。
import Foundation

struct EchoClaudeProvider: EchoProvider {
    let source: EchoSource = .claude

    let display = EchoProviderDisplay(
        title: "Claude Code",
        icon: "app-claude.svg",
        colorLight: "#D4896A",
        colorDark: "#C5805A"
    )

    let caps = EchoProviderCaps(
        canRename: true,
        canSyncLocal: true,
        canHandoff: true,
        canMoveOrigin: true,
        canDeleteOrigin: true,
        canAutoCleanOrigin: true,
        writesSessionFile: true,
        hasExternalIndex: false,
        hasCleanupSetting: true,
        supportsSharedIndex: true,
        shortIDLength: 8,
        envSessionIDKey: "CLAUDE_CODE_SESSION_ID"
    )

    var origin: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/projects") }
    var protectedPaths: [String] { [NSHomeDirectory() + "/.claude"] }
    var sessionsFolder: String { "projects" }
    var resumeCommand: String { "claude --resume" }
    var isInstalled: Bool { true }
    var skillDir: URL? { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/skills/ech") }
    var backupPrefKey: String { "backupClaude" }
    var autoDeletePrefKey: String? { "autoDelete" }
    var autoDeleteDaysPrefKey: String? { "autoDeleteDays" }

    func items(from root: URL?) throws -> [EchoBackup.Item] {
        try EchoBackup.claudeItems(root ?? origin)
    }

    func isSession(_ item: EchoBackup.Item) -> Bool {
        item.rel.split(separator: "/").count == 2 && item.rel.hasSuffix(".jsonl")
    }

    func scanBackupFiles(root: URL) -> [(url: URL, stamp: EchoFileStamp)] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        func list(_ u: URL, _ k: [URLResourceKey]? = nil) -> [URL] {
            ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: k)) ?? []).filter { !$0.lastPathComponent.hasPrefix(".") }
        }
        // 同一个会话在这台电脑的两个文件夹编码下都有时（同步到本机选了别的文件夹）只留最后写过的那份
        var newest: [String: (url: URL, stamp: EchoFileStamp)] = [:]
        for p in list(root) {
            for f in list(p, keys) where f.pathExtension == "jsonl" {
                guard let v = try? f.resourceValues(forKeys: Set(keys)) else { continue }
                let st = EchoFileStamp(size: Int64(v.fileSize ?? 0), mtime: v.contentModificationDate?.timeIntervalSince1970 ?? 0)
                if let o = newest[f.lastPathComponent], o.stamp.mtime >= st.mtime { continue }
                newest[f.lastPathComponent] = (f, st)
            }
        }
        return newest.values.sorted { $0.url.path < $1.url.path }
    }

    func sessionID(from url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }

    func originalURL(for session: EchoSession) -> URL? {
        let u = origin.appendingPathComponent(session.url.deletingLastPathComponent().lastPathComponent).appendingPathComponent(session.url.lastPathComponent)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    func findOriginSession(id: String) -> URL? {
        let fm = FileManager.default
        for d in (try? fm.contentsOfDirectory(atPath: origin.path)) ?? [] {
            let u = origin.appendingPathComponent(d).appendingPathComponent(id + ".jsonl")
            if fm.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    func loadTitles(appDir: URL) -> [String: String] { [:] }

    func readMeta(_ url: URL) throws -> EchoSessionMeta {
        try EchoSessionScan.read(url)
    }

    func isOwnFile(_ url: URL) throws -> Bool { true }

    func firstUserText(_ url: URL) -> String? {
        EchoExport.claudeCodexFirstUserText(url)
    }

    func parseConversation(_ url: URL, computer: String) throws -> EchoTranscript {
        try EchoExport.claudeConversation(url, computer: computer)
    }

    func readStats(_ url: URL, skip: Set<String>) throws -> (days: [String: EchoDayStat], ids: Set<String>) {
        try EchoStats.readClaude(url, skip: skip)
    }

    func storageKind(_ line: UnsafeBufferPointer<UInt8>) -> (EchoStorage.Kind, isMessage: Bool) {
        EchoStorage.kind(line)
    }

    func originStorage() -> (sessions: Int, bytes: Int64)? {
        EchoStorage.claude(origin)
    }

    func countGoneOriginSessions(in record: EchoBackupRecord) -> Int {
        let fm = FileManager.default
        return record.files.keys.filter {
            $0.hasSuffix(".jsonl") && $0.split(separator: "/").count == 2 && !fm.fileExists(atPath: origin.appendingPathComponent($0).path)
        }.count
    }

    func deletePaths(for session: EchoSession, original: URL?, isMine: Bool) -> EchoDelete.Paths {
        let rel = session.url.deletingLastPathComponent().lastPathComponent + "/" + session.url.lastPathComponent
        let record = session.url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("备份记录.json")
        return EchoDelete.Paths(original: original, backup: session.url, record: isMine ? record : nil, rel: rel)
    }

    func autoDeleteCandidates(appDir: URL, days: Int) -> [EchoAutoDelete.Candidate] {
        EchoAutoDelete.candidates(source: origin, computerDir: appDir, days: days)
    }

    func autoDeleteIfOn(appDir: URL) -> (count: Int, bytes: Int64)? {
        let res = EchoBackupJob.autoDeleteIfOn(appDir)
        let n = EchoHandoff.cleanup()   // 交接副本：另一台接手了、或放了 30 天的移走
        if n > 0 { NSLog("回响移走交接副本：%d 个", n) }
        return res
    }

    func moveOriginSessions(_ list: [EchoSession], to dir: String, backupFirst: Bool) -> (done: [EchoSession], error: Error?) {
        let root = EchoPrefs.backupRoot
        var done: [EchoSession] = [], firstError: Error?, moves: [String: String] = [:], keys: [String: String] = [:]
        for s in list {
            do {
                guard let p = EchoMove.paths(for: s, to: dir) else { throw EchoMove.fail("「\(s.meta.title)」在 \(s.computer) 上，请在该电脑上移动") }
                try EchoMove.move(p, sessionId: s.sessionId)
                moves[s.sessionId] = dir
                keys[EchoCollections.key(s, root: root)] = EchoCollections.key(p.newBackup, root: root)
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

    func backupOriginDBOnce() {}
}
