// 多应用：会话从哪些应用来，备份里怎么分文件夹。需求见 需求文档/版本需求/v0.8.0-多应用支持.html。
// 备份目录/<电脑名>/claude/（projects/、备份记录.json、移动记录.json）、备份目录/<电脑名>/codex/（sessions/…）；
// 已删除统计.json、备份日志.jsonl 在电脑这一级（各应用合在一起）。
import Foundation

/// 回响能备份的应用。各来源不一样的地方都写在这里的 switch 里（没有 default）：加一个来源，编译器会指出每一处要补的
enum EchoSource: String, CaseIterable, Codable, Identifiable {
    case claude, codex
    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }

    /// 备份目录/<电脑名>/ 下的子文件夹名
    var folder: String { rawValue }

    /// 原会话在本机的根目录
    var origin: URL {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        switch self {
        case .claude: return home.appendingPathComponent(".claude/projects")
        case .codex: return home.appendingPathComponent(".codex")
        }
    }

    /// 要备份的文件（origin 给了就从那里列，测试用）
    func items(from root: URL? = nil) throws -> [EchoBackup.Item] {
        switch self {
        case .claude: try EchoBackup.claudeItems(root ?? origin)
        case .codex: EchoBackup.codexItems(root ?? origin)
        }
    }

    /// 是会话本身：Claude 是项目目录下的 <会话>.jsonl（子代理的不算），Codex 是 rollout 文件（会话名索引不算）
    func isSession(_ f: EchoBackup.Item) -> Bool {
        switch self {
        case .claude: f.rel.split(separator: "/").count == 2 && f.rel.hasSuffix(".jsonl")
        case .codex: f.out.hasPrefix("sessions/")
        }
    }

    /// 备份文件夹（folder）里放会话的子文件夹
    var sessionsFolder: String {
        switch self {
        case .claude: "projects"
        case .codex: "sessions"
        }
    }

    /// 恢复命令里接着会话的那条命令
    var resumeCommand: String {
        switch self {
        case .claude: "claude --resume"
        case .codex: "codex resume"
        }
    }

    /// 回响能写这个应用的会话文件：改名、同步到本机、交给另一台电脑、按文件夹移动都靠它。
    /// Codex 的会话按日期存、名字在它自己的库里，这几样不做（移动只改 Codex 库里的文件夹）
    var writesSessionFile: Bool {
        switch self {
        case .claude: true
        case .codex: false
        }
    }
}

enum EchoLayout {
    /// 这台电脑某个应用的备份文件夹
    static func dir(_ computerDir: URL, _ s: EchoSource) -> URL { computerDir.appendingPathComponent(s.folder) }

    /// 一台电脑的备份里放会话的几个根目录（存在的）：claude/projects、codex/sessions
    static func sessionRoots(_ computerDir: URL) -> [(source: EchoSource, root: URL)] {
        let fm = FileManager.default
        let all = EchoSource.allCases.map { ($0, dir(computerDir, $0).appendingPathComponent($0.sessionsFolder)) }
        // 会话目录本身是符号链接时跟到真实位置（列目录不会自己跟进去）；路径上别处的链接不动，合集的键还按备份目录截
        return all.filter { fm.fileExists(atPath: $0.1.path) }.map { s, u in
            (s, (try? fm.destinationOfSymbolicLink(atPath: u.path)).map { URL(fileURLWithPath: $0, relativeTo: u.deletingLastPathComponent()).standardizedFileURL } ?? u)
        }
    }

    // MARK: 在设置里选备份位置

    /// 一台电脑的备份文件夹：有备份日志，或 claude/、codex/ 里有备份记录。备份位置那一级只放各台电脑的文件夹和合集.json，这几样都不会有
    static func isComputerDir(_ u: URL) -> Bool {
        let fm = FileManager.default
        func has(_ p: String) -> Bool { fm.fileExists(atPath: u.appendingPathComponent(p).path) }
        return has("备份日志.jsonl") || EchoSource.allCases.contains { has($0.folder + "/备份记录.json") }
    }

    /// 在设置里选的文件夹是一台电脑的备份，或里面 claude/、codex/ 这一级时，往上找到放各台电脑的那一级。
    /// 选进电脑这一层的话，备份会再套一层电脑名，原来的 claude/ 还会被当成一台叫 claude 的电脑
    static func sharedRoot(_ picked: URL) -> URL {
        var u = picked.standardizedFileURL
        for _ in 0..<2 {
            let appDir = EchoSource.allCases.contains { $0.folder == u.lastPathComponent }
                && FileManager.default.fileExists(atPath: u.appendingPathComponent("备份记录.json").path)
            guard appDir || isComputerDir(u), u.path != "/" else { break }
            u = u.deletingLastPathComponent()
        }
        return u
    }


}
