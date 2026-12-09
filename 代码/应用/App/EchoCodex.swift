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
        canSyncLocal: false,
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
    var backupEnabled: Bool { EchoPrefs.backupCodex }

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
        let name = url.deletingPathExtension().lastPathComponent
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
        let fm = FileManager.default
        let sessions = origin.appendingPathComponent("sessions")
        let e = fm.enumerator(at: sessions, includingPropertiesForKeys: nil)
        while let u = e?.nextObject() as? URL {
            if u.lastPathComponent.hasSuffix(id + ".jsonl") { return u }
        }
        return nil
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
