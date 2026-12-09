// 设置项：备份位置、电脑名、保留期限、备份频率、各种开关。回响和 ech 读写同一份（ech 从终端调用时显式指定回响的设置域），
// 测试程序用单独的一份。只放读写，不碰界面：改了主题由界面调 EchoTheme.apply()
import Foundation

enum EchoPrefs {
    /// 应用里是自己的设置；ech 从终端调用时没有应用的包身份，显式读回响的设置（备份目录等）。
    /// 测试程序用单独的一份（com.cyanext.echo.tests），每次从空的开始，不碰回响和别的程序的设置
    private static let d: UserDefaults = {
        #if TEST
        return UserDefaults(suiteName: "com.cyanext.echo.tests")!
        #else
        return Bundle.main.bundleIdentifier == "com.cyanext.echo" ? .standard : (UserDefaults(suiteName: "com.cyanext.echo") ?? .standard)
        #endif
    }()

    #if TEST
    static var store: UserDefaults { d }
    /// 测试开始时清空测试用的设置，备份位置、电脑名设成给的
    static func resetForTests(root: URL, computer: String) {
        d.removePersistentDomain(forName: "com.cyanext.echo.tests")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        backupRoot = root
        computerName = computer
    }
    #endif

    static var defaultComputerName: String {
        (Host.current().localizedName ?? "本机").replacingOccurrences(of: "/", with: "-")
    }

    /// 备份目录下的子文件夹名，两台电脑各用各的
    static var computerName: String {
        get { d.string(forKey: "computerName").flatMap { $0.trimmed.isEmpty ? nil : $0 } ?? defaultComputerName }
        set { d.set(newValue.trimmed.replacingOccurrences(of: "/", with: "-"), forKey: "computerName") }
    }

    /// 没在设置里选过位置时用的：有 iCloud 云盘放「iCloud 云盘/回响备份」（几台电脑共用），没有放「文稿/回响备份」；系统语言不是中文时文件夹叫「Echo Backup」
    static var defaultBackupRoot: URL { defaultBackupRoot(home: URL(fileURLWithPath: NSHomeDirectory())) }

    static func defaultBackupRoot(home: URL) -> URL {
        let fm = FileManager.default
        let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        let name = Locale.preferredLanguages.first?.hasPrefix("zh") == false ? "Echo Backup" : "回响备份"
        return fm.fileExists(atPath: icloud.path) ? icloud.appendingPathComponent(name) : home.appendingPathComponent("Documents/" + name)
    }

    /// 启动时把默认位置记进设置：之后开了 iCloud 云盘、建了旧文件夹，位置也不会变
    static func pinBackupRoot() {
        if d.string(forKey: "backupRoot") == nil { d.set(defaultBackupRoot.path, forKey: "backupRoot") }
    }

    static var backupRoot: URL {
        get { d.string(forKey: "backupRoot").map { URL(fileURLWithPath: $0) } ?? defaultBackupRoot }
        set { d.set(newValue.path, forKey: "backupRoot") }
    }

    static var computerDir: URL { backupRoot.appendingPathComponent(computerName) }
    /// 这台电脑 Claude 的备份：projects/、备份记录.json、移动记录.json（各应用分开放，见 EchoLayout）
    static var claudeDir: URL { EchoLayout.dir(computerDir, .claude) }
    static var codexDir: URL { EchoLayout.dir(computerDir, .codex) }
    static var antigravityDir: URL { EchoLayout.dir(computerDir, .antigravity) }

    private static func int(_ key: String, _ def: Int) -> Int { d.object(forKey: key) == nil ? def : d.integer(forKey: key) }

    /// 各类内容在备份里留多久（天）：-1 永久，0 不备份。默认：工具调用、工具结果 30 天，思考过程、系统记录不备份
    static var keepToolUse: Int { get { int("keepToolUse", 30) } set { d.set(newValue, forKey: "keepToolUse") } }
    static var keepToolResult: Int { get { int("keepToolResult", 30) } set { d.set(newValue, forKey: "keepToolResult") } }
    static var keepThinking: Int { get { int("keepThinking", 0) } set { d.set(newValue, forKey: "keepThinking") } }
    static var keepSystem: Int { get { int("keepSystem", 0) } set { d.set(newValue, forKey: "keepSystem") } }
    /// 图片和文件：默认 0 不备份
    static var keepMedia: Int { get { int("keepMedia", 0) } set { d.set(newValue, forKey: "keepMedia") } }
    static var policy: EchoPolicy { EchoPolicy(toolUse: keepToolUse, toolResult: keepToolResult, thinking: keepThinking, system: keepSystem, media: keepMedia) }

    /// 上次清理备份的时间；cleanRules 记清理规则的版本，升级后第一次把已有备份全部过一遍（连密钥打码）
    static var lastClean: Date? { get { d.object(forKey: "lastClean") as? Date } set { d.set(newValue, forKey: "lastClean") } }
    /// 多久备份一次（小时）：1（默认）、6、24（每天第一次开机或唤醒后）。没在设置里选过的跟着默认值走
    static var backupHours: Int { get { int("backupHours", 1) } set { d.set(newValue, forKey: "backupHours") } }
    /// 主题：system 跟随系统、light 浅色、dark 深色。左栏、设置和网页一起变：网页的深色跟着窗口的外观走
    static var theme: String { get { d.string(forKey: "theme") ?? "system" } set { d.set(newValue, forKey: "theme") } }
    /// 统一按供应商读写备份与自动清理开关（底层保留各家原有 UserDefaults 键，不丢已有配置）
    static func isBackupEnabled(_ s: EchoSource) -> Bool {
        let k = s.provider.backupPrefKey
        return d.object(forKey: k) == nil ? true : d.bool(forKey: k)
    }
    static func setBackupEnabled(_ s: EchoSource, _ on: Bool) { d.set(on, forKey: s.provider.backupPrefKey) }

    static func isAutoDeleteEnabled(_ s: EchoSource) -> Bool {
        guard let k = s.provider.autoDeletePrefKey else { return false }
        return d.object(forKey: k) == nil ? true : d.bool(forKey: k)
    }
    static func autoDeleteDays(for s: EchoSource) -> Int {
        guard let k = s.provider.autoDeleteDaysPrefKey else { return 30 }
        return int(k, 30)
    }

    /// 来源卡片上的勾：保留属性别名兼容已有调用
    static var backupClaude: Bool { get { isBackupEnabled(.claude) } set { setBackupEnabled(.claude, newValue) } }
    static var autoUpdate: Bool { get { d.object(forKey: "autoUpdate") == nil ? true : d.bool(forKey: "autoUpdate") } set { d.set(newValue, forKey: "autoUpdate") } }
    /// 图标显示在哪：both 程序坞和菜单栏（默认）、menubar 只在菜单栏、dock 只在程序坞。改了调 EchoMenuBar.apply()
    static var iconPlace: String { get { d.string(forKey: "iconPlace") ?? "both" } set { d.set(newValue, forKey: "iconPlace") } }
    static var backupCodex: Bool { get { isBackupEnabled(.codex) } set { setBackupEnabled(.codex, newValue) } }
    static var backupAntigravity: Bool { get { isBackupEnabled(.antigravity) } set { setBackupEnabled(.antigravity, newValue) } }
    static var hasCodex: Bool { EchoSource.codex.provider.isInstalled }
    /// 这次要备份的应用和各自的备份文件夹
    static var enabledSources: [(EchoSource, URL)] {
        EchoProviders.all.filter { $0.isInstalled && $0.backupEnabled }.map { ($0.source, EchoLayout.dir(computerDir, $0.source)) }
    }
    /// 上次备份成功：勾选的应用里最早的那个（都成功过才算这次备份完整）
    static var lastSuccess: Date? {
        let dates = enabledSources.map { EchoBackupRecord.load($0.1.appendingPathComponent("备份记录.json")).lastSuccess }
        return dates.contains(where: { $0 == nil }) ? nil : dates.compactMap { $0 }.min()
    }

    /// 自动删除 Claude 里不活跃的会话（默认开，30 天）
    static var autoDelete: Bool { get { d.object(forKey: "autoDelete") == nil ? true : d.bool(forKey: "autoDelete") } set { d.set(newValue, forKey: "autoDelete") } }
    static var autoDeleteDays: Int { get { int("autoDeleteDays", 30) } set { d.set(newValue, forKey: "autoDeleteDays") } }
    /// Codex 也自动清理（默认开，30 天）：Codex 自己不删会话，一直攒着
    static var autoDeleteCodex: Bool { get { d.object(forKey: "autoDeleteCodex") == nil ? true : d.bool(forKey: "autoDeleteCodex") } set { d.set(newValue, forKey: "autoDeleteCodex") } }
    static var autoDeleteCodexDays: Int { get { int("autoDeleteCodexDays", 30) } set { d.set(newValue, forKey: "autoDeleteCodexDays") } }

    static let cleanRulesVersion = 2   // 2：工具输出存成的文本文件也打码、也按期限到期，已有的备份全部过一遍
    static var cleanRules: Int { get { d.integer(forKey: "cleanRules") } set { d.set(newValue, forKey: "cleanRules") } }
    /// 升级时的一次性转换做到了第几步（EchoMigrate）
    static var migrated: Int { get { d.integer(forKey: "migrated") } set { d.set(newValue, forKey: "migrated") } }
    /// 自动接手时看过的交接副本（电脑/会话 ID/修改时间），同一份只接一次。回响和 ech 都读写这一处：
    /// 各记各的话，一边接过、用户又删掉的会话，会被另一边再写回 ~/.claude
    static var handoffDone: Set<String> {
        get { Set(d.stringArray(forKey: "接手过的交接副本") ?? []) }
        set { d.set(newValue.sorted(), forKey: "接手过的交接副本") }
    }
}
