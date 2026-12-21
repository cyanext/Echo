// 一次性配置迁移：升级到 Go 核心时，把旧版 macOS UserDefaults 配置无损迁移到 ~/Library/Application Support/回响/config.json
import Foundation

enum MigrateDefaults {
    static var supportDir: URL {
        let envMap = ProcessInfo.processInfo.environment
        if let env = envMap["ECHO_SUPPORT_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: env)
        }
        if let env = envMap["ECHO_HOME"], !env.isEmpty {
            return URL(fileURLWithPath: env)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("回响")
    }

    static var configURL: URL { supportDir.appendingPathComponent("config.json") }

    static func runIfNeeded() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: configURL.path) else { return }
        let d = UserDefaults.standard
        // 仅在旧版确实写过偏好时迁移，避免全新安装跳过新手引导
        let hasLegacy = d.object(forKey: "backupRoot") != nil || d.bool(forKey: "onboarded")
        guard hasLegacy else { return }

        func boolOr(_ key: String, _ def: Bool) -> Bool {
            d.object(forKey: key) == nil ? def : d.bool(forKey: key)
        }
        func intOr(_ key: String, _ def: Int) -> Int {
            d.object(forKey: key) == nil ? def : d.integer(forKey: key)
        }

        var computer = (d.string(forKey: "computerName") ?? Host.current().localizedName ?? "本机")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
        while computer.hasPrefix(".") { computer.removeFirst() }
        if computer.isEmpty || computer == "." || computer == ".." { computer = "本机" }

        // 字段名与 internal/config/config.go 100% 对齐，避免升级丢保留期限或误清 Claude 原会话
        let payload: [String: Any] = [
            "schemaVersion": 1,
            "onboarded": d.bool(forKey: "onboarded"),
            "computerName": computer,
            "backupDir": d.string(forKey: "backupRoot") ?? "",
            "backupHours": intOr("backupHours", 1),
            "theme": d.string(forKey: "theme") ?? "system",
            "autoUpdate": boolOr("autoUpdate", true),
            "launchAtLogin": boolOr("wantLogin", false),
            "sources": [
                "claude": boolOr("backupClaude", true),
                "codex": boolOr("backupCodex", true),
                "antigravity": boolOr("backupAntigravity", true),
            ],
            "autoClean": boolOr("autoDelete", false),
            "cleanDays": intOr("autoDeleteDays", 30),
            "autoCleanCodex": boolOr("autoDeleteCodex", false),
            "cleanDaysCodex": intOr("autoDeleteCodexDays", 30),
            "keepToolUse": intOr("keepToolUse", 30),
            "keepToolResult": intOr("keepToolResult", 30),
            "keepThinking": intOr("keepThinking", 0),
            "keepSystem": intOr("keepSystem", 0),
            "keepMedia": intOr("keepMedia", 0),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? fm.createDirectory(at: supportDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? data.write(to: configURL, options: .atomic)
        chmod(configURL.path, 0o600)
    }
}
