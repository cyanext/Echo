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
        Step(id: 2, added: "0.20.0", removeAfter: "0.22.0",
             what: "备份去掉的请求记录改成一行占位、行号和原记录对齐：原记录还在的 Claude 会话下次备份时整份重写",
             run: { realign() }),
    ]

    /// 已经删掉的步里编号最大的，和删的时候让人先装的那一版（还带着这些步的最后一版）。删掉一步时改这两个
    static let removedUpTo = 1, bridge = "0.20.0"

    /// 删掉几步以后，这台电脑能不能直接升上来：以前用过（备份过）、转换却没做到 removedUpTo 的，缺的那几步代码已经没了，要先装 bridge 打开一次；
    /// 新装的（没备份过）没有旧数据，直接当作做过了。返回挡不挡、转换从第几步往后做
    static func gate(migrated: Int, usedBefore: Bool, removedUpTo: Int = removedUpTo) -> (blocked: Bool, migrated: Int) {
        guard migrated < removedUpTo else { return (false, migrated) }
        return usedBefore ? (true, migrated) : (false, removedUpTo)
    }

    /// 应用启动时调：没做过的按顺序做，有一步没做完就停下。版本太旧、跳过了已删掉的转换时返回给用户看的提示。
    /// 在启动时同步做完，不要挪到后台：自动更新经过中间版后接着升，靠的是检查更新时转换已经做完
    @discardableResult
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

    // MARK: 2 备份的行号和原记录对齐（加在 0.20.0，0.22.0 后删）

    /// 以前备份删掉了请求记录的行，行号和原记录对不上（共享索引、ech search 给的是原记录的行号）。备份记录里去掉 Claude 的会话文件、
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
