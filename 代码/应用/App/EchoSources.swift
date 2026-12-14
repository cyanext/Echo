// 多应用与供应商架构：定义 EchoProvider 协议、能力字段（Caps）、外观配置和全局登记表（EchoProviders）。
// 公共层和前端只通过协议与 Caps 交互，不按供应商名字写分支；新增供应商只需新增实现文件并在 EchoProviders.all 登记一行。
import Foundation

/// 供应商的能力描述：公共层、设置、右键菜单与命令行只读这里，不按供应商名硬编码分支
struct EchoProviderCaps: Equatable {
    var canRename: Bool              // 能否改名（写回原会话文件）
    var canSyncLocal: Bool           // 能否同步到本机
    var canHandoff: Bool             // 能否交给另一台电脑
    var canMoveOrigin: Bool          // 能否改原应用的会话文件夹（false 时只记回响移动记录）
    var canDeleteOrigin: Bool        // 删除时是否连同本机原会话一起移到废纸篓（false 时严格只读原库）
    var canAutoCleanOrigin: Bool     // 是否支持自动清理本机非活跃原会话
    var writesSessionFile: Bool      // 是否直接写原会话文件
    var hasExternalIndex: Bool       // 是否有独立于会话文件的元数据索引（如 session_index.jsonl）
    var hasCleanupSetting: Bool      // 是否有原应用自动清理期限设置（如 Claude 的 cleanupPeriodDays）
    var supportsSharedIndex: Bool    // 是否接入共享索引（会话索引.sqlite）
    var shortIDLength: Int           // 短 ID 长度（Claude 8，Codex 13）
    var envSessionIDKey: String      // 运行中注入的环境变量名
}

/// 供应商在界面和总览里的静态外观（总览前端由它动态驱动，不再写死供应商列表）
struct EchoProviderDisplay: Equatable {
    var title: String                // 显示名
    var icon: String                 // 图标文件名（如 app-claude.svg）
    var colorLight: String           // 浅色主题柱状图/图例色
    var colorDark: String            // 深色主题柱状图/图例色
}

/// 外部元数据索引里可补全的字段（如 Codex/Antigravity 的 session_index.jsonl）
struct EchoExternalMeta: Equatable {
    var title: String?
    var cwd: String?
    var sub: Bool?
}

/// 接入一家 AI 编程应用要实现的协议（不引入 SwiftUI/AppKit，供核心层与测试共用）
protocol EchoProvider {
    var source: EchoSource { get }
    var display: EchoProviderDisplay { get }
    var caps: EchoProviderCaps { get }

    /// 原会话在本机的根目录
    var origin: URL { get }
    /// 受保护目录（禁止目录改名/移动误伤）
    var protectedPaths: [String] { get }
    /// 备份目录/<电脑名>/<folder>/ 下放会话的子目录名
    var sessionsFolder: String { get }
    /// 恢复命令前缀（如 claude --resume、codex resume）
    var resumeCommand: String { get }
    /// 本机是否安装了该应用
    var isInstalled: Bool { get }
    /// 配套 ech skill 安装路径（本机未安装时返回 nil）
    var skillDir: URL? { get }

    /// 备份与自动清理在 UserDefaults 中的键名（兼容历史设置键）
    var backupPrefKey: String { get }
    var autoDeletePrefKey: String? { get }
    var autoDeleteDaysPrefKey: String? { get }

    /// 备份开关（读写 EchoPrefs）
    var backupEnabled: Bool { get }

    // MARK: 1. 文件发现与定位
    func items(from root: URL?) throws -> [EchoBackup.Item]
    func isSession(_ item: EchoBackup.Item) -> Bool
    func scanBackupFiles(root: URL) -> [(url: URL, stamp: EchoFileStamp)]
    func sessionID(from url: URL) -> String
    func originalURL(for session: EchoSession) -> URL?
    func hasLocalResumeFile(for session: EchoSession) -> Bool
    func findOriginSession(id: String) -> URL?

    // MARK: 2. 外部元数据与列表扫描
    func loadTitles(appDir: URL) -> [String: String]
    func loadExternalMeta(appDir: URL) -> [String: EchoExternalMeta]
    func exportExternalIndex(from root: URL?, to appDir: URL)
    func readMeta(_ url: URL) throws -> EchoSessionMeta

    // MARK: 3. 对话解析、统计与存储分类
    func isOwnFile(_ url: URL) throws -> Bool
    func firstUserText(_ url: URL) -> String?
    func parseConversation(_ url: URL, computer: String) throws -> EchoTranscript
    func readStats(_ url: URL, skip: Set<String>) throws -> (days: [String: EchoDayStat], ids: Set<String>)
    func storageKind(_ line: UnsafeBufferPointer<UInt8>) -> (EchoStorage.Kind, isMessage: Bool)
    func originStorage() -> (sessions: Int, bytes: Int64)?
    func countGoneOriginSessions(in record: EchoBackupRecord) -> Int

    // MARK: 4. 删除、自动清理与移动
    func deletePaths(for session: EchoSession, original: URL?, isMine: Bool) -> EchoDelete.Paths
    func autoDeleteCandidates(appDir: URL, days: Int) -> [EchoAutoDelete.Candidate]
    func autoDeleteIfOn(appDir: URL) -> (count: Int, bytes: Int64)?
    func moveOriginSessions(_ list: [EchoSession], to dir: String, backupFirst: Bool) -> (done: [EchoSession], error: Error?)
    func backupOriginDBOnce()
}

extension EchoProvider {
    var autoDeletePrefKey: String? { nil }
    var autoDeleteDaysPrefKey: String? { nil }
    var backupEnabled: Bool { EchoPrefs.isBackupEnabled(source) }

    func loadExternalMeta(appDir: URL) -> [String: EchoExternalMeta] {
        loadTitles(appDir: appDir).mapValues { EchoExternalMeta(title: $0) }
    }

    func hasLocalResumeFile(for session: EchoSession) -> Bool {
        originalURL(for: session) != nil
    }

    func exportExternalIndex(from root: URL?, to appDir: URL) {}
    func autoDeleteCandidates(appDir: URL, days: Int) -> [EchoAutoDelete.Candidate] { [] }
}

/// 回响能备份的应用标识。具体行为和能力委托给 EchoProviders 登记的适配器
enum EchoSource: String, CaseIterable, Codable, Identifiable {
    case claude, codex, antigravity
    var id: String { rawValue }

    var provider: any EchoProvider { EchoProviders.of(self) }
    var display: EchoProviderDisplay { provider.display }
    var caps: EchoProviderCaps { provider.caps }

    var title: String { display.title }

    /// 备份目录/<电脑名>/ 下的子文件夹名
    var folder: String { rawValue }

    /// 原会话在本机的根目录
    var origin: URL { provider.origin }

    /// 要备份的文件（root 给了就从那里列，测试用）
    func items(from root: URL? = nil) throws -> [EchoBackup.Item] { try provider.items(from: root) }

    /// 是否是会话文件本身（子代理、索引文件不算）
    func isSession(_ f: EchoBackup.Item) -> Bool { provider.isSession(f) }

    /// 备份文件夹（folder）里放会话的子文件夹
    var sessionsFolder: String { provider.sessionsFolder }

    /// 恢复命令里接着会话的那条命令
    var resumeCommand: String { provider.resumeCommand }

    /// 回响能否直接写该应用的会话文件
    var writesSessionFile: Bool { caps.writesSessionFile }
}

/// 供应商全局登记表：新增供应商只需新增 Echo<Name>.swift 并在 all 里登记一行
enum EchoProviders {
    static let all: [any EchoProvider] = [
        EchoClaudeProvider(),
        EchoCodexProvider(),
        EchoAntigravityProvider(),
    ]

    static func of(_ source: EchoSource) -> any EchoProvider {
        guard let p = all.first(where: { $0.source == source }) else {
            fatalError("未登记的供应商：\(source.rawValue)")
        }
        return p
    }

    /// 按文件内容特征识别所属供应商（默认回退为 Claude）
    static func detect(file url: URL) throws -> any EchoProvider {
        for p in all where p.source != .claude {
            if try p.isOwnFile(url) { return p }
        }
        return of(.claude)
    }

    /// 给总览前端下发的应用元数据（驱动筛选器、图例、颜色，前端不再写死列表）
    static func overviewMetadata() -> [[String: String]] {
        all.map { p in
            [
                "id": p.source.rawValue,
                "title": p.display.title,
                "icon": p.display.icon,
                "colorLight": p.display.colorLight,
                "colorDark": p.display.colorDark,
            ]
        }
    }
}

enum EchoLayout {
    /// 这台电脑某个应用的备份文件夹
    static func dir(_ computerDir: URL, _ s: EchoSource) -> URL { computerDir.appendingPathComponent(s.folder) }

    /// 一台电脑的备份里放会话的几个根目录（存在的）：claude/projects、codex/sessions 等
    static func sessionRoots(_ computerDir: URL) -> [(source: EchoSource, root: URL)] {
        let fm = FileManager.default
        let all = EchoProviders.all.map { ($0.source, dir(computerDir, $0.source).appendingPathComponent($0.sessionsFolder)) }
        // 会话目录本身是符号链接时跟到真实位置（列目录不会自己跟进去）；路径上别处的链接不动，合集的键还按备份目录截
        return all.filter { fm.fileExists(atPath: $0.1.path) }.map { s, u in
            (s, (try? fm.destinationOfSymbolicLink(atPath: u.path)).map { URL(fileURLWithPath: $0, relativeTo: u.deletingLastPathComponent()).standardizedFileURL } ?? u)
        }
    }

    // MARK: 在设置里选备份位置

    /// 一台电脑的备份文件夹：有备份日志，或某应用子目录里有备份记录。备份位置那一级只放各台电脑的文件夹和合集.json，这几样都不会有
    static func isComputerDir(_ u: URL) -> Bool {
        let fm = FileManager.default
        func has(_ p: String) -> Bool { fm.fileExists(atPath: u.appendingPathComponent(p).path) }
        return has("备份日志.jsonl") || EchoProviders.all.contains { has($0.source.folder + "/备份记录.json") }
    }

    /// 在设置里选的文件夹是一台电脑的备份，或里面某应用这一级时，往上找到放各台电脑的那一级。
    /// 选进电脑这一层的话，备份会再套一层电脑名，原来的 claude/ 还会被当成一台叫 claude 的电脑
    static func sharedRoot(_ picked: URL) -> URL {
        var u = picked.standardizedFileURL
        for _ in 0..<2 {
            let appDir = EchoProviders.all.contains { $0.source.folder == u.lastPathComponent }
                && FileManager.default.fileExists(atPath: u.appendingPathComponent("备份记录.json").path)
            guard appDir || isComputerDir(u), u.path != "/" else { break }
            u = u.deletingLastPathComponent()
        }
        return u
    }
}
