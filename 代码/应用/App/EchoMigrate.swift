// 升级时的一次性转换：旧版本留下的数据，新版第一次打开时转成现在的样子；之后的代码只认现在的样子，不留新旧两套读法。
// 每一步写明加在哪一版、到哪一版可以删（什么时候删、怎么知道能删见 开发说明「升级时的转换」）。做完的记进设置（EchoPrefs.migrated），
// 也写进每行备份日志（step），有一步没做完（中途失败）就停在那一步，下次启动接着做。
// 只转这台电脑自己的数据（设置、自己的备份文件夹）。几台电脑共用的（备份位置那一级的合集.json、别的电脑的文件夹）不在这里转：
// 别的电脑还开着旧版时会读不懂；真要转，先让每台电脑在自己的备份文件夹里记下版本，等都升上来再转
import Foundation

enum EchoMigrate {
    struct Step {
        let id: Int
        let added: String, removeAfter: String   // 加在哪一版；这一版发出去以后可以删
        let what: String
        let run: () -> Bool                       // 返回做完没有：没做完下次启动再做
    }

    static let steps: [Step] = [
        Step(id: 1, added: "0.17.0", removeAfter: "0.19.0",
             what: "备份位置多套了一层电脑名（0.13.5 至 0.14.1 设置里能选进某台电脑的备份文件夹）：改回放各台电脑的那一级，多套那层的备份挪回来",
             run: { nestedRoot() }),
        Step(id: 2, added: "0.20.0", removeAfter: "0.22.0",
             what: "备份去掉的请求记录改成一行占位、行号和原记录对齐：原记录还在的 Claude 会话下次备份时整份重写",
             run: { realign() }),
    ]

    /// 已经删掉的步里编号最大的，和删的时候让人先装的那一版（还带着这些步的最后一版）。删掉一步时改这两个
    static let removedUpTo = 0, bridge = ""

    /// 删掉几步以后，这台电脑能不能直接升上来：以前用过（备份过）、转换却没做到 removedUpTo 的，缺的那几步代码已经没了，要先装 bridge 打开一次；
    /// 新装的（没备份过）没有旧数据，直接当作做过了。返回挡不挡、转换从第几步往后做
    static func gate(migrated: Int, usedBefore: Bool, removedUpTo: Int = removedUpTo) -> (blocked: Bool, migrated: Int) {
        guard migrated < removedUpTo else { return (false, migrated) }
        return usedBefore ? (true, migrated) : (false, removedUpTo)
    }

    /// 应用启动时调：没做过的按顺序做，有一步没做完就停下。版本太旧、跳过了已删掉的转换时返回给用户看的提示。
    /// 在启动时同步做完，不要挪到后台：自动更新经过中间版后接着升，靠的是检查更新时转换已经做完
    static func runPending() -> String? {
        let g = gate(migrated: EchoPrefs.migrated, usedBefore: EchoPrefs.lastSuccess != nil)
        if g.blocked { return "这台电脑上的回响版本太旧，直接升到这一版会少几步数据转换：请先安装回响 \(bridge) 打开一次，再升到最新版" }
        EchoPrefs.migrated = g.migrated
        for s in steps where s.id > EchoPrefs.migrated {
            guard s.run() else { NSLog("回响：升级转换第 %d 步没做完，下次启动接着做：%@", s.id, s.what); return nil }
            EchoPrefs.migrated = s.id
        }
        return nil
    }

    // MARK: 1 备份位置多套一层（加在 0.17.0，0.19.0 后删）

    /// 设置里的备份位置是一台电脑的备份文件夹时改回上一级；设错那段时间写进 <电脑名>/<电脑名>/ 的备份挪回 <电脑名>/。
    /// trash 测试时换成直接删。挪回时有失败返回 false
    static func nestedRoot(trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> Bool {
        let root = EchoPrefs.backupRoot.standardizedFileURL, fixed = EchoLayout.sharedRoot(root)
        if fixed.path != root.path {
            NSLog("回响：备份位置是一台电脑的备份文件夹，改用上一级：%@ → %@", root.path, fixed.path)
            EchoPrefs.backupRoot = fixed
        }
        let r = rescueNested(EchoPrefs.computerDir, name: EchoPrefs.computerName, trash: trash)
        if r.moved > 0 { NSLog("回响：多套那层的 %d 个文件挪回了 %@", r.moved, EchoPrefs.computerDir.path) }
        return r.failed == 0
    }

    /// 多套那层里这边没有的文件直接挪过来（那段时间新建、之后又被自动清理的会话只在那层有）；两边都有的会话文件留新的，旧的移到废纸篓；
    /// 已删除统计、移动记录合到一起，备份日志接在后面；其余两边都有的（备份记录等）留这边的。都挪回来后，那层剩下的移到废纸篓
    static func rescueNested(_ computerDir: URL, name: String, trash: (URL) throws -> Void) -> (moved: Int, failed: Int) {
        let fm = FileManager.default
        let nested = computerDir.appendingPathComponent(name)
        guard EchoLayout.isComputerDir(nested), let en = fm.enumerator(at: nested, includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey]) else { return (0, 0) }
        let base = nested.standardizedFileURL.path + "/"
        var moved = 0, failed = 0
        for case let u as URL in en {
            guard (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true, u.lastPathComponent != ".DS_Store" else { continue }
            let rel = String(u.standardizedFileURL.path.dropFirst(base.count))
            let to = computerDir.appendingPathComponent(rel)
            do {
                if !fm.fileExists(atPath: to.path) {
                    try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: u, to: to)
                    moved += 1
                } else if rel == "已删除统计.json" {
                    try EchoDeleted.add(EchoDeleted.load(nested), computerDir)
                    try fm.removeItem(at: u)
                } else if u.lastPathComponent == "移动记录.json" {
                    try EchoMoved.add(EchoMoved.load(u.deletingLastPathComponent()), to.deletingLastPathComponent())
                    try fm.removeItem(at: u)
                } else if rel == "备份日志.jsonl" {
                    let h = try FileHandle(forWritingTo: to)
                    defer { try? h.close() }
                    try h.seekToEnd()
                    try h.write(contentsOf: try Data(contentsOf: u))
                    try fm.removeItem(at: u)
                } else if u.pathExtension == "jsonl" || u.lastPathComponent.hasSuffix(".jsonl.zst") {
                    let t = { (x: URL) in (try? x.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
                    guard t(u) > t(to) else { continue }
                    try trash(to)
                    try fm.moveItem(at: u, to: to)
                    moved += 1
                }
            } catch {
                failed += 1
                NSLog("回响：多套的那层备份没挪回来：%@：%@", rel, error.localizedDescription)
            }
        }
        if failed == 0 {
            do { try trash(nested) } catch { failed += 1; NSLog("回响：多套的那层没移到废纸篓：%@", error.localizedDescription) }
        }
        return (moved, failed)
    }

    // MARK: 2 备份的行号和原记录对齐（加在 0.20.0，0.22.0 后删）

    /// 以前备份删掉了请求记录的行，行号和原记录对不上（共享索引、ech find 给的是原记录的行号）。备份记录里去掉 Claude 的会话文件、
    /// 追加记录里去掉它们的备份，下次备份时原记录还在的整份重写（请求记录换成占位）；原记录已经不在的照旧，那些不进共享索引
    static func realign(_ dir: URL = EchoPrefs.computerDir.appendingPathComponent(EchoSource.claude.folder)) -> Bool {
        let url = dir.appendingPathComponent("备份记录.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        var r = EchoBackupRecord.load(url)
        let sessions = r.files.keys.filter { $0.hasSuffix(".jsonl") }
        guard !sessions.isEmpty else { return true }
        for k in sessions { r.files[k] = nil }
        do { try r.save(url) } catch { NSLog("回响：备份记录没改成：%@", error.localizedDescription); return false }
        let base = dir.appendingPathComponent(EchoSource.claude.sessionsFolder).standardizedFileURL.path + "/"
        EchoAppend.merge(Dictionary(uniqueKeysWithValues: EchoAppend.load().keys.filter { $0.hasPrefix(base) }.map { ($0, EchoAppend.State?.none) }))
        return true
    }
}
