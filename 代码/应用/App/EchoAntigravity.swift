// Antigravity 供应商适配器：合并 ~/.gemini/antigravity-cli（CLI 优先）与 ~/.gemini/antigravity（桌面/IDE），
// 严格只读原库：备份 transcript_full.jsonl、聚合元数据导出 session_index.jsonl、过滤 /rewind 撤回步骤、
// 对话解析与工具名归一化、Token 统计和存储分类。
import Foundation

struct EchoAntigravityProvider: EchoProvider {
    let source: EchoSource = .antigravity

    let display = EchoProviderDisplay(
        title: "Antigravity",
        icon: "app-antigravity.svg",
        colorLight: "#3B9B9E",
        colorDark: "#4BA9AC"
    )

    let caps = EchoProviderCaps(
        canRename: false,
        canSyncLocal: false,
        canHandoff: false,
        canMoveOrigin: false,
        canDeleteOrigin: false,
        canAutoCleanOrigin: false,
        writesSessionFile: false,
        hasExternalIndex: true,
        hasCleanupSetting: false,
        supportsSharedIndex: true,
        shortIDLength: 8,
        envSessionIDKey: "ANTIGRAVITY_CONVERSATION_ID"
    )

    static var cliOrigin: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini/antigravity-cli") }
    static var desktopOrigin: URL { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini/antigravity") }
    static var allOrigins: [URL] { [cliOrigin, desktopOrigin] }

    var origin: URL { Self.cliOrigin }
    var protectedPaths: [String] { [NSHomeDirectory() + "/.gemini"] }
    var sessionsFolder: String { "sessions" }
    var resumeCommand: String { "agy -r" }
    var isInstalled: Bool {
        Self.allOrigins.contains { FileManager.default.fileExists(atPath: $0.appendingPathComponent("brain").path) }
    }
    var skillDir: URL? {
        let gemini = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini")
        return FileManager.default.fileExists(atPath: gemini.path) ? gemini.appendingPathComponent("config/skills/ech") : nil
    }
    var backupPrefKey: String { "backupAntigravity" }

    func items(from root: URL?) throws -> [EchoBackup.Item] {
        EchoAntigravity.items(roots: root.map { [$0] } ?? Self.allOrigins)
    }

    func isSession(_ item: EchoBackup.Item) -> Bool {
        item.out.hasPrefix("sessions/") && item.out.hasSuffix(".jsonl") && item.out.split(separator: "/").count == 2
    }

    func scanBackupFiles(root: URL) -> [(url: URL, stamp: EchoFileStamp)] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let list = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: keys)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") && $0.pathExtension == "jsonl" }
        return list.compactMap { f in
            guard let v = try? f.resourceValues(forKeys: Set(keys)) else { return nil }
            return (f, EchoFileStamp(size: Int64(v.fileSize ?? 0), mtime: v.contentModificationDate?.timeIntervalSince1970 ?? 0))
        }.sorted { $0.url.path < $1.url.path }
    }

    func sessionID(from url: URL) -> String {
        EchoAntigravity.sessionID(from: url)
    }

    func originalURL(for session: EchoSession) -> URL? {
        findOriginSession(id: session.sessionId)
    }

    func findOriginSession(id: String) -> URL? {
        EchoAntigravity.findOriginSession(id: id, roots: Self.allOrigins)
    }

    func loadTitles(appDir: URL) -> [String: String] {
        loadExternalMeta(appDir: appDir).compactMapValues(\.title)
    }

    func loadExternalMeta(appDir: URL) -> [String: EchoExternalMeta] {
        EchoAntigravity.loadSessionIndex(appDir: appDir)
    }

    func exportExternalIndex(from root: URL?, to appDir: URL) {
        EchoAntigravity.exportSessionIndex(roots: root.map { [$0] } ?? Self.allOrigins, to: appDir)
    }

    func readMeta(_ url: URL) throws -> EchoSessionMeta {
        try EchoAntigravity.readMeta(url)
    }

    func isOwnFile(_ url: URL) throws -> Bool {
        try EchoAntigravity.isOwnFile(url)
    }

    func firstUserText(_ url: URL) -> String? {
        EchoAntigravity.firstUserText(url)
    }

    func parseConversation(_ url: URL, computer: String) throws -> EchoTranscript {
        try EchoAntigravity.conversation(url, computer: computer)
    }

    func readStats(_ url: URL, skip: Set<String>) throws -> (days: [String: EchoDayStat], ids: Set<String>) {
        try EchoAntigravity.readStats(url, skip: skip)
    }

    func storageKind(_ line: UnsafeBufferPointer<UInt8>) -> (EchoStorage.Kind, isMessage: Bool) {
        EchoAntigravity.storageKind(line)
    }

    func originStorage() -> (sessions: Int, bytes: Int64)? {
        EchoAntigravity.originStorage(roots: Self.allOrigins)
    }

    func countGoneOriginSessions(in record: EchoBackupRecord) -> Int {
        let fm = FileManager.default
        let origins = Self.allOrigins
        return record.files.keys.filter { k in
            k.hasSuffix("/transcript_full.jsonl") && !origins.contains { fm.fileExists(atPath: $0.appendingPathComponent(k).path) }
        }.count
    }

    func deletePaths(for session: EchoSession, original: URL?, isMine: Bool) -> EchoDelete.Paths {
        // 首期对 ~/.gemini 严格只读：无论如何只删回响自己的备份，不碰原文件
        let appDir = session.url.deletingLastPathComponent().deletingLastPathComponent()
        let rel = "brain/\(session.sessionId)/.system_generated/logs/transcript_full.jsonl"
        return EchoDelete.Paths(original: nil, backup: session.url, record: isMine ? appDir.appendingPathComponent("备份记录.json") : nil, rel: rel)
    }

    func autoDeleteIfOn(appDir: URL) -> (count: Int, bytes: Int64)? { nil }

    func moveOriginSessions(_ list: [EchoSession], to dir: String, backupFirst: Bool) -> (done: [EchoSession], error: Error?) {
        ([], nil)
    }

    func backupOriginDBOnce() {}
}

// MARK: - Antigravity 核心读写与解析（只读原库）

enum EchoAntigravity {
    static let linePrefix = Array("{\"step_index\":".utf8)
    private static let statKeys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]

    private static let nUserInput = Array("\"type\":\"USER_INPUT\"".utf8)
    private static let nPlanner = Array("\"type\":\"PLANNER_RESPONSE\"".utf8)
    private static let nGeneric = Array("\"type\":\"GENERIC\"".utf8)
    private static let nCheckpoint = Array("\"type\":\"CHECKPOINT\"".utf8)
    private static let nSystem = Array("\"type\":\"SYSTEM_MESSAGE\"".utf8)
    private static let nToolCalls = Array("\"tool_calls\":[".utf8)
    private static let nContent = Array("\"content\":\"".utf8)
    private static let nThinking = Array("\"thinking\":\"".utf8)

    private static let metaTagsRe = try! NSRegularExpression(pattern: #"<(?:ADDITIONAL_METADATA|USER_SETTINGS_CHANGE)>[\s\S]*?</(?:ADDITIONAL_METADATA|USER_SETTINGS_CHANGE)>"#)
    private static let subagentRe = try! NSRegularExpression(pattern: #"\[Message\][^\n]*?\bsender=([0-9a-zA-Z_-]{6,64})(?=\s)[^\n]*?\bcontent=([\s\S]+)$"#)
    private static let genericHeaderRe = try! NSRegularExpression(pattern: #"^(?:(?:Created At|Completed At|Duration):[^\n]*(?:\n|$))+"#)

    private struct Stop: Error {}

    /// 快速判定一行是否为 Antigravity 记录
    static func isLine(_ b: UnsafeBufferPointer<UInt8>) -> Bool {
        b.count >= linePrefix.count && b.prefix(linePrefix.count).elementsEqual(linePrefix)
    }

    /// 字节级快速读取行首 {"step_index":N 中的整数 N
    static func fastStepIndex(_ b: UnsafeBufferPointer<UInt8>) -> Int? {
        guard isLine(b) else { return nil }
        var i = linePrefix.count
        while i < b.count, b[i] == 0x20 || b[i] == 0x09 { i += 1 }
        guard i < b.count, b[i] >= 48, b[i] <= 57 else { return nil }
        var v = 0
        while i < b.count, b[i] >= 48, b[i] <= 57 {
            v = v * 10 + Int(b[i] - 48)
            i += 1
        }
        return v
    }

    /// 首行以 {"step_index": 开头即判定为 Antigravity 会话文件
    static func isOwnFile(_ url: URL) throws -> Bool {
        var matched = false
        do {
            try EchoLines.each(url) { line in
                let b = EchoLines.trim(line)
                guard !b.isEmpty else { return }
                matched = isLine(b)
                throw Stop()
            }
        } catch is Stop {}
        return matched
    }

    /// 兼容备份路径（sessions/<UUID>.jsonl）与原路径（brain/<UUID>/.system_generated/logs/transcript_full.jsonl）
    static func sessionID(from url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        if name == "transcript_full" || name == "transcript" {
            let brainSession = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            if !brainSession.lastPathComponent.isEmpty { return brainSession.lastPathComponent }
        }
        return name
    }

    static func findOriginSession(id: String, roots: [URL]) -> URL? {
        let fm = FileManager.default
        for r in roots {
            let u = r.appendingPathComponent("brain/\(id)/.system_generated/logs/transcript_full.jsonl")
            if fm.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    // MARK: 1. 文件发现与原库统计

    private static func fileStamp(_ url: URL) -> EchoFileStamp? {
        guard let v = try? url.resourceValues(forKeys: Set(statKeys)), v.isRegularFile == true else { return nil }
        return EchoFileStamp(size: Int64(v.fileSize ?? 0), mtime: v.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }

    /// 合并发现多个根目录（CLI 优先，桌面版次之）下的会话与媒体文件，按会话 UUID 去重
    static func items(roots: [URL], keepMedia: Int = EchoPrefs.keepMedia) -> [EchoBackup.Item] {
        let fm = FileManager.default
        var out: [EchoBackup.Item] = []
        var seenSessions = Set<String>()
        for root in roots {
            let brain = root.appendingPathComponent("brain")
            guard let dirs = try? fm.contentsOfDirectory(at: brain, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) else { continue }
            for dir in dirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let uuid = dir.lastPathComponent
                let logFile = dir.appendingPathComponent(".system_generated/logs/transcript_full.jsonl")
                guard let st = fileStamp(logFile), seenSessions.insert(uuid).inserted else { continue }
                let rel = "brain/\(uuid)/.system_generated/logs/transcript_full.jsonl"
                out.append(EchoBackup.Item(rel: rel, url: logFile, out: "sessions/\(uuid).jsonl", stamp: st, action: .slim))

                if keepMedia != 0 {
                    var seenMedia = Set<String>()
                    let mediaDirs: [(sub: String, prefix: String)] = [
                        (".system_generated/logs/media", ""),
                        (".user_uploaded", "uploaded-"),
                    ]
                    for m in mediaDirs {
                        let mDir = dir.appendingPathComponent(m.sub)
                        guard let files = try? fm.contentsOfDirectory(at: mDir, includingPropertiesForKeys: statKeys, options: .skipsHiddenFiles) else { continue }
                        for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                            guard let mst = fileStamp(f) else { continue }
                            let rawName = f.lastPathComponent
                            let outName = seenMedia.insert(rawName).inserted ? rawName : (m.prefix + rawName)
                            let mRel = "brain/\(uuid)/\(m.sub)/\(rawName)"
                            out.append(EchoBackup.Item(rel: mRel, url: f, out: "sessions/\(uuid)/media/\(outName)", stamp: mst, action: .copy))
                        }
                    }
                }
            }
        }
        return out
    }

    static func originStorage(roots: [URL]) -> (sessions: Int, bytes: Int64)? {
        let all = items(roots: roots, keepMedia: 0).filter { $0.out.hasPrefix("sessions/") && $0.out.hasSuffix(".jsonl") }
        guard !all.isEmpty else { return nil }
        let meta = collectMetadata(roots: roots)
        let mainCount = all.filter { it in
            let sid = sessionID(from: it.url)
            return !(meta[sid]?.parentId.isEmpty == false)
        }.count
        let bytes = all.reduce(Int64(0)) { $0 + $1.stamp.size }
        return (mainCount, bytes)
    }

    // MARK: 2. 元数据聚合与 session_index.jsonl 导出

    struct IndexEntry: Equatable {
        var id: String
        var title: String = ""
        var cwd: String = ""
        var parentId: String = ""
        var archived: Bool = false
        var source: String = "cli"
    }

    /// 解析 workspace_uris：支持 JSON 数组（如 ["file:///Users/a/code/%E5%9B%9E%E5%93%8D"]）或单个 file:// URI / 路径
    static func parseWorkspaceURIs(_ raw: String) -> String {
        let s = raw.trimmed
        guard !s.isEmpty else { return "" }
        var first = s
        if s.hasPrefix("["), let arr = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String], let u = arr.first(where: { !$0.trimmed.isEmpty }) {
            first = u.trimmed
        }
        if first.hasPrefix("file://") {
            let withoutScheme = String(first.dropFirst("file://".count))
            first = withoutScheme.removingPercentEncoding ?? withoutScheme
        }
        while first.count > 1 && first.hasSuffix("/") { first.removeLast() }
        return first
    }

    /// 解码 Protobuf TextFormat（.pbtxt）字符串值：支持标准转义与 UTF-8 八进制转义（如 \345\233\236）
    static func unescapePbtxtString(_ raw: String) -> String {
        let bytes = Array(raw.utf8)
        var out: [UInt8] = []
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x5C, i + 1 < bytes.count {
                let next = bytes[i + 1]
                switch next {
                case UInt8(ascii: "n"): out.append(0x0A); i += 2
                case UInt8(ascii: "r"): out.append(0x0D); i += 2
                case UInt8(ascii: "t"): out.append(0x09); i += 2
                case UInt8(ascii: "\""): out.append(0x22); i += 2
                case UInt8(ascii: "'"): out.append(0x27); i += 2
                case UInt8(ascii: "\\"): out.append(0x5C); i += 2
                case UInt8(ascii: "0")...UInt8(ascii: "7"):
                    var val = 0, cnt = 0
                    var j = i + 1
                    while j < bytes.count, cnt < 3, bytes[j] >= UInt8(ascii: "0"), bytes[j] <= UInt8(ascii: "7") {
                        val = val * 8 + Int(bytes[j] - UInt8(ascii: "0"))
                        j += 1; cnt += 1
                    }
                    out.append(UInt8(val & 0xFF))
                    i = j
                case UInt8(ascii: "x"):
                    var val = 0, cnt = 0
                    var j = i + 2
                    while j < bytes.count, cnt < 2 {
                        let c = bytes[j]
                        let d: Int? = (48...57).contains(c) ? Int(c - 48) : (65...70).contains(c) ? Int(c - 55) : (97...102).contains(c) ? Int(c - 87) : nil
                        guard let d else { break }
                        val = val * 16 + d; j += 1; cnt += 1
                    }
                    if cnt > 0 { out.append(UInt8(val & 0xFF)); i = j } else { out.append(bytes[i]); i += 1 }
                default:
                    out.append(next); i += 2
                }
            } else {
                out.append(bytes[i])
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// 解析 annotations/<UUID>.pbtxt（如 title: "新标题" / archived: true）
    static func parsePbtxt(_ text: String) -> (title: String?, archived: Bool) {
        var title: String?
        var archived = false
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("title") {
                if let colon = line.firstIndex(of: ":") {
                    let rest = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    if rest.hasPrefix("\""), rest.count >= 2, rest.hasSuffix("\"") {
                        let inner = String(rest.dropFirst().dropLast())
                        let decoded = unescapePbtxtString(inner).trimmed
                        if !decoded.isEmpty { title = decoded }
                    }
                }
            } else if line.hasPrefix("archived") {
                if let colon = line.firstIndex(of: ":") {
                    let rest = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces).lowercased()
                    if rest == "true" || rest == "1" { archived = true }
                }
            }
        }
        return (title, archived)
    }

    /// 只读聚合单个或多个根目录下 conversation_summaries.db、history.jsonl、annotations/*.pbtxt 与 subagents/*.json
    /// roots 按优先级排序（CLI 在前，桌面版在后）
    static func collectMetadata(roots: [URL]) -> [String: IndexEntry] {
        let fm = FileManager.default
        var map: [String: IndexEntry] = [:]
        var hasAnnotationTitle = Set<String>()
        var cliPresent = Set<String>()

        func ensure(_ id: String, sourceTag: String) {
            if map[id] == nil { map[id] = IndexEntry(id: id, source: sourceTag) }
        }

        // 先反序处理（低优先级桌面版先写，高优先级 CLI 后覆写非空字段）
        for (revIdx, root) in roots.reversed().enumerated() {
            let isPrimary = (revIdx == roots.count - 1)
            let defaultTag = root.lastPathComponent.contains("cli") || isPrimary ? "cli" : "desktop"

            // 1. 扫描 brain/<UUID> 与 subagents/*.json
            let brain = root.appendingPathComponent("brain")
            if let dirs = try? fm.contentsOfDirectory(at: brain, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) {
                for dir in dirs {
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
                    let uuid = dir.lastPathComponent
                    let logFile = dir.appendingPathComponent(".system_generated/logs/transcript_full.jsonl")
                    if fm.fileExists(atPath: logFile.path) {
                        ensure(uuid, sourceTag: defaultTag)
                        if defaultTag == "cli" { cliPresent.insert(uuid); map[uuid]!.source = "cli" }
                    }
                    let subDir = dir.appendingPathComponent(".system_generated/subagents")
                    if let subs = try? fm.contentsOfDirectory(at: subDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                        for sf in subs where sf.pathExtension == "json" {
                            let subID = sf.deletingPathExtension().lastPathComponent
                            guard !subID.isEmpty else { continue }
                            ensure(subID, sourceTag: defaultTag)
                            if map[subID]!.parentId.isEmpty { map[subID]!.parentId = uuid }
                        }
                    }
                }
            }

            // 2. 只读读取 conversation_summaries.db
            let dbURL = root.appendingPathComponent("conversation_summaries.db")
            if fm.fileExists(atPath: dbURL.path), let db = try? EchoDB(dbURL, readonly: true) {
                var cols = Set<String>()
                try? db.rows("PRAGMA table_info(conversation_summaries)") { cols.insert($0.text(1)) }
                if cols.contains("conversation_id") {
                    let selTitle = cols.contains("title") ? "COALESCE(title, '')" : "''"
                    let selWS = cols.contains("workspace_uris") ? "COALESCE(workspace_uris, '')" : "''"
                    let selParent = cols.contains("parent_conversation_id") ? "COALESCE(parent_conversation_id, '')" : "''"
                    let selDepth = cols.contains("nesting_depth") ? "COALESCE(nesting_depth, 0)" : "0"
                    let selSrc = cols.contains("source") ? "COALESCE(source, '')" : "''"
                    let sql = "SELECT conversation_id, \(selTitle), \(selWS), \(selParent), \(selDepth), \(selSrc) FROM conversation_summaries"
                    try? db.rows(sql) { st in
                        let id = st.text(0).trimmed
                        guard !id.isEmpty else { return }
                        let title = st.text(1).trimmed
                        let cwd = parseWorkspaceURIs(st.text(2))
                        let parent = st.text(3).trimmed
                        let depth = st.int(4)
                        let srcStr = st.text(5)
                        let tag = srcStr.uppercased().contains("CLI") ? "cli" : defaultTag
                        ensure(id, sourceTag: tag)
                        if !title.isEmpty && !hasAnnotationTitle.contains(id) { map[id]!.title = title }
                        if !cwd.isEmpty { map[id]!.cwd = cwd }
                        if !parent.isEmpty { map[id]!.parentId = parent }
                        else if depth > 0 && map[id]!.parentId.isEmpty { map[id]!.parentId = "subagent" }
                        if cliPresent.contains(id) || tag == "cli" { map[id]!.source = "cli" }
                    }
                }
            }

            // 3. 读取 history.jsonl 补全缺失的 workspace 真实路径
            let historyURL = root.appendingPathComponent("history.jsonl")
            if fm.fileExists(atPath: historyURL.path) {
                var histCwd: [String: String] = [:]
                try? EchoLines.each(historyURL) { line in
                    guard let d = (try? JSONSerialization.jsonObject(with: Data(buffer: EchoLines.trim(line)))) as? [String: Any] else { return }
                    let id = (d["conversationId"] as? String ?? d["conversation_id"] as? String ?? "").trimmed
                    let ws = (d["workspace"] as? String ?? "").trimmed
                    if !id.isEmpty, !ws.isEmpty {
                        var path = ws
                        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
                        histCwd[id] = path
                    }
                }
                for (id, cwd) in histCwd {
                    ensure(id, sourceTag: defaultTag)
                    if map[id]!.cwd.isEmpty { map[id]!.cwd = cwd }
                }
            }

            // 4. 读取 annotations/<UUID>.pbtxt（用户手动改名优先级最高）
            let annDir = root.appendingPathComponent("annotations")
            if let files = try? fm.contentsOfDirectory(at: annDir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles) {
                for f in files where f.pathExtension == "pbtxt" {
                    let id = f.deletingPathExtension().lastPathComponent
                    guard !id.isEmpty, let text = try? String(contentsOf: f, encoding: .utf8) else { continue }
                    let (t, arch) = parsePbtxt(text)
                    ensure(id, sourceTag: defaultTag)
                    if let t, !t.isEmpty {
                        map[id]!.title = t
                        hasAnnotationTitle.insert(id)
                    }
                    if arch { map[id]!.archived = true }
                }
            }
        }
        return map
    }

    /// 导出轻量 session_index.jsonl 到备份文件夹（内容未变时不重写，减少 iCloud 同步抖动）
    static func exportSessionIndex(roots: [URL], to appDir: URL) {
        let meta = collectMetadata(roots: roots)
        guard !meta.isEmpty else { return }
        var data = Data()
        for id in meta.keys.sorted() {
            let e = meta[id]!
            var obj: [String: Any] = [
                "id": e.id,
                "title": e.title,
                "cwd": e.cwd,
                "parent_id": e.parentId,
                "archived": e.archived,
                "source": e.source,
            ]
            if obj["parent_id"] as? String == "" { obj["parent_id"] = "" }
            guard let line = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]) else { continue }
            data.append(line)
            data.append(0x0A)
        }
        let dst = appDir.appendingPathComponent("session_index.jsonl")
        if let old = try? Data(contentsOf: dst), old == data { return }
        try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        try? data.write(to: dst, options: .atomic)
    }

    /// 从备份目录读取 session_index.jsonl（供 EchoLibrary.scan 补全 title / cwd / sub）
    static func loadSessionIndex(appDir: URL) -> [String: EchoExternalMeta] {
        var out: [String: EchoExternalMeta] = [:]
        let file = appDir.appendingPathComponent("session_index.jsonl")
        try? EchoLines.each(file) { line in
            guard let d = (try? JSONSerialization.jsonObject(with: Data(buffer: EchoLines.trim(line)))) as? [String: Any],
                  let id = d["id"] as? String, !id.isEmpty else { return }
            let title = (d["title"] as? String)?.trimmed
            let cwd = (d["cwd"] as? String)?.trimmed
            let parent = (d["parent_id"] as? String)?.trimmed ?? ""
            let isSub = !parent.isEmpty || EchoExport.truthy(d["sub"])
            out[id] = EchoExternalMeta(
                title: (title?.isEmpty == false) ? title : nil,
                cwd: (cwd?.isEmpty == false) ? cwd : nil,
                sub: isSub ? true : nil
            )
        }
        return out
    }

    /// 从会话文件往上找 antigravity/session_index.jsonl，取单个会话的 title / cwd
    static func lookupSessionIndex(_ url: URL, _ sid: String) -> EchoExternalMeta? {
        var d = url.standardizedFileURL.deletingLastPathComponent()
        for _ in 0..<3 {
            let f = d.appendingPathComponent("session_index.jsonl")
            if FileManager.default.fileExists(atPath: f.path) {
                return loadSessionIndex(appDir: d)[sid]
            }
            d = d.deletingLastPathComponent()
        }
        return nil
    }

    // MARK: 3. /rewind 撤回过滤与内容提取

    /// 从后往前过滤 /rewind 撤回的旧步骤（同 step_index 的中间态 RUNNING 也会被后面的 DONE 覆盖）
    static func dropRewound<T>(_ entries: [(step: Int, item: T)]) -> [T] {
        var kept: [T] = []
        var minSeen = Int.max
        for e in entries.reversed() {
            if e.step < minSeen {
                kept.append(e.item)
                minSeen = e.step
            }
        }
        return kept.reversed()
    }

    /// 提取 USER_INPUT 中的用户正文：优先取 <USER_REQUEST>...</USER_REQUEST>（用最后一个闭合标签防止正文含字面标签）
    static func extractUserRequest(_ raw: String) -> String {
        if let start = raw.range(of: "<USER_REQUEST>"),
           let end = raw.range(of: "</USER_REQUEST>", options: .backwards, range: start.upperBound..<raw.endIndex) {
            return String(raw[start.upperBound..<end.lowerBound]).trimmed
        }
        let cleaned = metaTagsRe.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "")
        return cleaned.trimmed
    }

    /// 解析 SYSTEM_MESSAGE 中的子代理报告（仅匹配 sender=<UUID/ID> 后跟空白，不匹配 sender=<UUID>/task-<n>）
    static func parseSubagentMessage(_ raw: String) -> (sender: String, body: String)? {
        guard raw.contains("[Message]"), raw.contains("sender="), raw.contains("content=") else { return nil }
        var text = raw.trimmed
        if text.hasSuffix("</SYSTEM_MESSAGE>") {
            text = String(text.dropLast("</SYSTEM_MESSAGE>".count)).trimmed
        }
        let ns = text as NSString
        guard let m = subagentRe.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let sender = ns.substring(with: m.range(at: 1)).trimmed
        let body = ns.substring(with: m.range(at: 2)).trimmed
        guard !sender.isEmpty, !body.isEmpty else { return nil }
        return (sender, body)
    }

    /// 去掉 GENERIC 工具结果开头的 Created At / Completed At / Duration 元数据头
    static func stripGenericHeader(_ raw: String) -> String {
        let ns = raw as NSString
        let m = genericHeaderRe.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length))
        guard let m else { return raw }
        return ns.substring(from: m.range.upperBound)
    }

    // MARK: 4. 工具参数解码与工具名归一化

    /// 解码可能被双重 JSON 编码的 args（及其字符串字段）
    static func decodeArgs(_ raw: Any?) -> Any {
        if let s = raw as? String {
            if let inner = EchoExport.cleanedInner(s) { return [EchoSlim.cleanedKey: inner] }
            if let o = (try? JSONSerialization.jsonObject(with: Data(s.utf8), options: .fragmentsAllowed)) as? [String: Any] {
                return decodeNestedStrings(o)
            }
            return ["input": s]
        }
        if let d = raw as? [String: Any] {
            if d[EchoSlim.cleanedKey] != nil { return d }
            return decodeNestedStrings(d)
        }
        return [String: Any]()
    }

    private static func decodeNestedStrings(_ dict: [String: Any]) -> [String: Any] {
        var out = dict
        for (k, v) in dict {
            guard let s = v as? String else { continue }
            let t = s.trimmed
            guard (t.hasPrefix("{") && t.hasSuffix("}")) || (t.hasPrefix("[") && t.hasSuffix("]")),
                  let decoded = try? JSONSerialization.jsonObject(with: Data(t.utf8)) else { continue }
            if decoded is [String: Any] || decoded is [Any] { out[k] = decoded }
        }
        return out
    }

    /// 工具名与核心参数归一化，对齐 Claude Code 渲染器、索引和分支能力
    static func normalizeTool(name rawName: String, rawArgs: Any?) -> (name: String, input: Any) {
        let decoded = decodeArgs(rawArgs)
        guard var d = decoded as? [String: Any] else { return (rawName, decoded) }
        if d[EchoSlim.cleanedKey] != nil {
            return (normalizedToolName(rawName, args: d), d)
        }
        switch rawName {
        case "run_command":
            if d["command"] == nil, let cmd = d["CommandLine"] as? String { d["command"] = cmd }
            if d["description"] == nil, let desc = d["toolSummary"] as? String { d["description"] = desc }
            return ("Bash", d)
        case "write_file", "write_to_file":
            if d["file_path"] == nil, let p = d["Path"] as? String ?? d["TargetFile"] as? String { d["file_path"] = p }
            return ("Write", d)
        case "edit_file", "replace_file_content":
            if d["file_path"] == nil, let p = d["Path"] as? String ?? d["TargetFile"] as? String { d["file_path"] = p }
            let isMulti = d["Edits"] is [Any]
            return (isMulti ? "MultiEdit" : "Edit", d)
        case "read_file", "view_file":
            if d["file_path"] == nil, let p = d["Path"] as? String ?? d["AbsolutePath"] as? String { d["file_path"] = p }
            return ("Read", d)
        case "grep_search":
            if d["pattern"] == nil, let q = d["Query"] as? String { d["pattern"] = q }
            if d["path"] == nil, let p = d["SearchPath"] as? String { d["path"] = p }
            return ("Grep", d)
        case "search_web":
            return ("WebSearch", d)
        case "read_url_content":
            if d["url"] == nil, let u = d["Url"] as? String { d["url"] = u }
            return ("WebFetch", d)
        case "invoke_subagent":
            if d["prompt"] == nil, let p = d["Prompt"] as? String { d["prompt"] = p }
            if d["description"] == nil, let r = d["Role"] as? String { d["description"] = r }
            return ("Agent", d)
        case "ask_question":
            return ("AskUserQuestion", d)
        case "update_steps":
            if d["todos"] == nil, let steps = d["steps"] as? [[String: Any]] {
                d["todos"] = steps.map { st -> [String: Any] in
                    let rawStatus = st["status"] as? String ?? "pending"
                    let status = rawStatus == "done" ? "completed" : rawStatus
                    return ["content": st["title"] as? String ?? "", "status": status]
                }
            }
            return ("TodoWrite", d)
        default:
            return (rawName, d)
        }
    }

    private static func normalizedToolName(_ rawName: String, args: [String: Any]) -> String {
        switch rawName {
        case "run_command": return "Bash"
        case "write_file", "write_to_file": return "Write"
        case "edit_file", "replace_file_content": return args["Edits"] is [Any] ? "MultiEdit" : "Edit"
        case "read_file", "view_file": return "Read"
        case "grep_search": return "Grep"
        case "search_web": return "WebSearch"
        case "read_url_content": return "WebFetch"
        case "invoke_subagent": return "Agent"
        case "ask_question": return "AskUserQuestion"
        case "update_steps": return "TodoWrite"
        default: return rawName
        }
    }

    // MARK: 5. 列表扫描、首条用户消息与对话解析

    private struct StepLine {
        var step: Int
        var line: Int
        var dict: [String: Any]
    }

    private static func loadSteps(_ url: URL) throws -> [StepLine] {
        var raw: [(step: Int, item: StepLine)] = []
        var ln = 0
        try EchoLines.each(url) { line in
            ln += 1
            let b = EchoLines.trim(line)
            guard isLine(b), let step = fastStepIndex(b),
                  let d = (try? JSONSerialization.jsonObject(with: Data(buffer: b))) as? [String: Any] else { return }
            raw.append((step, StepLine(step: step, line: ln, dict: d)))
        }
        return dropRewound(raw)
    }

    static func firstUserText(_ url: URL) -> String? {
        guard let steps = try? loadSteps(url) else { return nil }
        for s in steps where s.dict["type"] as? String == "USER_INPUT" {
            let text = extractUserRequest(s.dict["content"] as? String ?? "")
            if !text.isEmpty { return text }
        }
        return nil
    }

    static func readMeta(_ url: URL) throws -> EchoSessionMeta {
        let steps = try loadSteps(url)
        var m = EchoSessionMeta()
        m.sid = sessionID(from: url)
        var firstUser = "", hasAI = false
        for s in steps {
            let t = s.dict["type"] as? String ?? ""
            let ts = s.dict["created_at"] as? String ?? ""
            if t == "USER_INPUT" {
                let text = extractUserRequest(s.dict["content"] as? String ?? "")
                let hasMedia = (s.dict["media"] as? [Any])?.isEmpty == false
                if !text.isEmpty || hasMedia {
                    if m.start.isEmpty { m.start = ts }
                    if !ts.isEmpty { m.end = ts }
                    if firstUser.isEmpty, !text.isEmpty { firstUser = text.prefix40 }
                }
            } else if t == "PLANNER_RESPONSE" {
                hasAI = true
                if m.start.isEmpty { m.start = ts }
                if !ts.isEmpty { m.end = ts }
            } else if !ts.isEmpty {
                if !m.start.isEmpty { m.end = ts }
            }
        }
        m.title = !firstUser.isEmpty ? firstUser : (m.sid ?? "")
        if firstUser.isEmpty && !hasAI { m.empty = true }
        return m
    }

    static func conversation(_ url: URL, computer: String) throws -> EchoTranscript {
        let sid = sessionID(from: url)
        var meta = EchoTranscript.Meta(id: sid, computer: computer, app: "antigravity")
        if let ext = lookupSessionIndex(url, sid) {
            if let t = ext.title, !t.isEmpty { meta.title = t }
            if let cwd = ext.cwd, !cwd.isEmpty { meta.cwd = cwd }
        }
        let steps = try loadSteps(url)
        var turns: [EchoTurn] = []
        var tools: [String: (turn: Int, block: Int)] = [:]
        var cur: Int?

        func reply(_ ts: String, _ ln: Int) -> Int {
            if let cur { return cur }
            turns.append(EchoTurn(role: .assistant, ts: ts, line: ln))
            cur = turns.count - 1
            return cur!
        }

        for s in steps {
            let d = s.dict
            let t = d["type"] as? String ?? ""
            let ts = d["created_at"] as? String ?? ""
            if !ts.isEmpty {
                if meta.start.isEmpty { meta.start = ts }
                meta.end = ts
            }

            switch t {
            case "USER_INPUT":
                var text = extractUserRequest(d["content"] as? String ?? "")
                let media = d["media"] as? [Any] ?? []
                if !media.isEmpty {
                    let note = media.count == 1 ? "[附件]" : "[附件 ×\(media.count)]"
                    text = text.isEmpty ? note : (text + "\n" + note)
                }
                guard !text.isEmpty else { continue }
                turns.append(EchoTurn(role: .user, ts: ts, text: text, line: s.line))
                cur = nil

            case "PLANNER_RESPONSE":
                let thinking = d["thinking"] as? String ?? ""
                let content = d["content"] as? String ?? ""
                let toolCalls = d["tool_calls"] as? [[String: Any]] ?? []
                guard !thinking.trimmed.isEmpty || !content.trimmed.isEmpty || !toolCalls.isEmpty else { continue }
                let ti = reply(ts, s.line)
                if !thinking.trimmed.isEmpty {
                    if let size = EchoExport.thinkingCleaned(thinking.trimmed) {
                        turns[ti].blocks.append(EchoBlock(kind: .thinking, cleaned: size, line: s.line))
                    } else {
                        turns[ti].blocks.append(EchoBlock(kind: .thinking, text: thinking, line: s.line))
                    }
                }
                if !content.trimmed.isEmpty {
                    turns[ti].blocks.append(EchoBlock(kind: .text, text: content, line: s.line))
                }
                for (k, tc) in toolCalls.enumerated() {
                    let rawName = tc["name"] as? String ?? ""
                    let (name, input) = normalizeTool(name: rawName, rawArgs: tc["args"])
                    tools["s\(s.step + 1 + k)"] = (ti, turns[ti].blocks.count)
                    turns[ti].blocks.append(EchoBlock(kind: .tool, name: name, input: input, line: s.line))
                }

            case "GENERIC":
                guard let at = tools["s\(s.step)"] else { continue }
                let status = (d["status"] as? String ?? "").uppercased()
                let rawContent = d["content"] as? String ?? ""
                let body = rawContent.hasPrefix("[\(EchoSlim.cleanedKey)：") ? rawContent : stripGenericHeader(rawContent)
                if status == "ERROR" {
                    let err = (d["error"] as? String ?? "").trimmed
                    turns[at.turn].blocks[at.block].result = !err.isEmpty ? err : body
                    turns[at.turn].blocks[at.block].isError = true
                } else if status == "CANCELED" {
                    turns[at.turn].blocks[at.block].result = body.trimmed.isEmpty ? "已取消" : body
                } else if status == "RUNNING" {
                    if !body.trimmed.isEmpty { turns[at.turn].blocks[at.block].result = body }
                } else {
                    turns[at.turn].blocks[at.block].result = body
                }

            case "CHECKPOINT":
                let text = (d["content"] as? String ?? "").trimmed
                guard !text.isEmpty else { continue }
                turns.append(EchoTurn(role: .summary, ts: ts, text: text, trigger: "auto", line: s.line))
                cur = nil

            case "SYSTEM_MESSAGE":
                if let sub = parseSubagentMessage(d["content"] as? String ?? "") {
                    turns.append(EchoTurn(role: .system, ts: ts, text: "[\(sub.sender.prefix(8))] \(sub.body)", line: s.line))
                }

            default:
                break
            }
        }

        turns.removeAll { $0.role == .assistant && $0.blocks.isEmpty }
        if meta.title.isEmpty {
            meta.title = turns.first(where: { $0.role == .user })?.text.prefix40 ?? meta.id
        }
        return EchoTranscript(meta: meta, turns: turns)
    }

    // MARK: 6. Token 统计与存储分类

    static func readStats(_ url: URL, skip: Set<String> = []) throws -> (days: [String: EchoDayStat], ids: Set<String>) {
        let steps = try loadSteps(url)
        var days: [String: EchoDayStat] = [:]
        var seen = Set<String>()
        var offsets: [Int: Int] = [:]
        var lastModel = "?"

        func touch(_ ts: String) -> String? {
            guard let t = EchoStats.epoch(ts) else { return nil }
            let day = EchoStats.localDay(t, &offsets)
            var s = days[day, default: .init()]
            s.a = s.a == 0 ? t : min(s.a, t)
            s.b = max(s.b, t)
            days[day] = s
            return day
        }

        var turnDay: String?
        var turnLastTs: Double?
        var turnMs: Double = 0
        let maxStepGap: Double = 1800   // 超过 30 分钟的空档视为挂起/中断，不计入 AI 连续工作时长

        func finishTurn() {
            if let d = turnDay, turnMs > 0 {
                var st = days[d, default: .init()]
                st.ms += turnMs
                st.lg = max(st.lg, turnMs)
                days[d] = st
            }
            turnDay = nil
            turnLastTs = nil
            turnMs = 0
        }

        for s in steps {
            let d = s.dict
            let t = d["type"] as? String ?? ""
            let ts = d["created_at"] as? String ?? ""
            let key = "agy:\(s.step):\(ts)"
            if let m = d["model"] as? String, !m.isEmpty { lastModel = m }

            switch t {
            case "USER_INPUT":
                let text = extractUserRequest(d["content"] as? String ?? "")
                let hasMedia = (d["media"] as? [Any])?.isEmpty == false
                guard !text.isEmpty || hasMedia else { continue }
                guard seen.insert(key).inserted, !skip.contains(key), let day = touch(ts) else { continue }
                finishTurn()
                days[day, default: .init()].m += 1
                if let ep = EchoStats.epoch(ts) {
                    turnDay = day
                    turnLastTs = ep
                }

            case "PLANNER_RESPONSE", "CHECKPOINT":
                let inp = (d["input_tokens"] as? NSNumber)?.doubleValue ?? 0
                let out = (d["output_tokens"] as? NSNumber)?.doubleValue ?? 0
                let cacheRead = (d["cache_read_tokens"] as? NSNumber)?.doubleValue ?? 0
                guard seen.insert(key).inserted, !skip.contains(key), let day = touch(ts) else { continue }
                if let ep = EchoStats.epoch(ts), let prev = turnLastTs {
                    let gap = ep - prev
                    if gap > 0, gap <= maxStepGap { turnMs += gap * 1000 }
                    turnLastTs = ep
                }
                if inp > 0 || out > 0 || cacheRead > 0 {
                    let model = (d["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? lastModel
                    // 与 EchoDayStat.k 保持一致：[输入, 输出, 读缓存, 写缓存 5 分钟, 写缓存 1 小时]
                    let add = [inp, out, cacheRead, 0, 0]
                    days[day]!.k[model] = zip(days[day]!.k[model] ?? [0, 0, 0, 0, 0], add).map { $0 + $1 }
                }

            default:
                _ = touch(ts)
                if let ep = EchoStats.epoch(ts), let prev = turnLastTs {
                    let gap = ep - prev
                    if gap > 0, gap <= maxStepGap { turnMs += gap * 1000 }
                    turnLastTs = ep
                }
            }
        }
        finishTurn()
        return (days, seen)
    }

    static func storageKind(_ b: UnsafeBufferPointer<UInt8>) -> (EchoStorage.Kind, isMessage: Bool) {
        if EchoLines.has(b, nUserInput) { return (.message, true) }
        if EchoLines.has(b, nPlanner) {
            if EchoLines.has(b, nToolCalls), !EchoLines.has(b, nContent) { return (.toolUse, false) }
            if EchoLines.has(b, nContent) { return (.message, true) }
            if EchoLines.has(b, nThinking) { return (.thinking, false) }
            return (.message, false)
        }
        if EchoLines.has(b, nGeneric) { return (.toolResult, false) }
        if EchoLines.has(b, nCheckpoint) || EchoLines.has(b, nSystem) { return (.system, false) }
        return (.system, false)
    }
}
