// 一次备份：接手另一台交出的会话、备份勾选的应用、清理到期内容、自动清理非活跃会话、写备份日志。
// 回响（立即备份、定时备份）和 ech backup 共用，不碰界面，在后台线程调用
import Foundation

/// 回响的备份一次：勾选的应用一个个备份，成功后清理到期内容、自动清理非活跃会话，写备份日志。
/// 应用的「立即备份」和 ech backup 共用；两边同时跑时，后来的等先来的跑完（EchoBackupLock）
enum EchoBackupJob {
    static func run(progress: @escaping (Int, Int) -> Void = { _, _ in }) -> (result: Result<EchoBackupResult, Error>, logs: [[String: Any]]) {
        EchoBackupLock.hold { locked(progress: progress) }
    }

    private static func locked(progress: @escaping (Int, Int) -> Void) -> (result: Result<EchoBackupResult, Error>, logs: [[String: Any]]) {
        let dir = EchoPrefs.computerDir, sources = EchoPrefs.enabledSources
        let started = ISO8601DateFormatter().string(from: Date())
        var logs: [[String: Any]] = []
        // 另一台电脑交出的会话先自动接到本机，这次备份就带上它，那台下次备份时据此移走交接副本
        if sources.contains(where: { $0.0.caps.canHandoff }) {
            let r = EchoHandoff.receive(done: EchoPrefs.handoffDone)
            EchoPrefs.handoffDone = r.done
            if !r.got.isEmpty { NSLog("回响自动接手：%@", r.got.map { "\($0.title)（\($0.from)）" }.joined(separator: "、")) }
        }
        let r = Result { () -> EchoBackupResult in
            let lists = try sources.map { s, d -> (EchoSource, [EchoBackup.Item], URL) in
                (s, try s.items(), d)
            }
            let total = lists.reduce(0) { $0 + $1.1.count }
            progress(0, total)
            var all = EchoBackupResult(), before = 0
            for (src, items, d) in lists {
                let one = try EchoBackup.run(items: items, computerDir: d, policy: EchoPrefs.policy) { n, _ in progress(before + n, total) }
                src.provider.exportExternalIndex(from: nil, to: d)
                before += items.count
                logs.append(EchoBackupLog.entry(started, src, one))
                all.copied += one.copied; all.appended += one.appended; all.skipped += one.skipped; all.total += one.total
                all.bytesIn += one.bytesIn; all.bytesOut += one.bytesOut; all.failures += one.failures; all.seconds += one.seconds
            }
            return all
        }
        if case .success(let res) = r, res.failures.isEmpty {
            if let c = cleanIfDue(dir) { logs.append(["t": started, "app": "", "cleanFiles": c.rewritten, "cleanFreed": c.freed]) }
            for (src, appDir) in sources {
                // 自动清理非活跃会话：各来源按各自能力与开关执行
                if let a = src.provider.autoDeleteIfOn(appDir: appDir) {
                    logs.append(["t": started, "app": src.rawValue, "autoDel": a.count, "autoDelBytes": a.bytes])
                }
            }
        }
        if case .failure(let e) = r { logs.append(["t": started, "app": "", "error": e.localizedDescription]) }
        // 共享索引跟着追一遍：回响不常驻监视原记录，备份完、搜之前各追一次
        if sources.contains(where: { $0.0.caps.supportsSharedIndex }) {
            do { try EchoShared.catchUp() } catch { NSLog("回响：更新共享索引失败：%@", error.localizedDescription) }
        }
        EchoBackupLog.append(dir, logs)
        return (r, logs)
    }

    /// 备份成功后清理备份：每天最多一次；升级后第一次全部过一遍。在后台线程调用。跑了返回结果（记进备份日志）
    @discardableResult
    static func cleanIfDue(_ dir: URL, now: Date = Date()) -> EchoClean.Result? {
        let first = EchoPrefs.cleanRules < EchoPrefs.cleanRulesVersion
        if !first, let d = EchoPrefs.lastClean, Calendar.current.isDate(d, inSameDayAs: now) { return nil }
        var policy = EchoPrefs.policy
        policy.now = now
        do {
            let r = try EchoClean.run(computerDir: dir, policy: policy, force: first)
            NSLog("回响清理：%d 个文件，重写 %d 个，释放 %.1fMB，失败 %d", r.files, r.rewritten, Double(r.freed) / 1e6, r.failures.count)
            for f in r.failures { NSLog("回响清理失败：%@：%@", f.path, f.message) }
            if r.failures.isEmpty, first { EchoPrefs.cleanRules = EchoPrefs.cleanRulesVersion }
            EchoPrefs.lastClean = now
            return r
        } catch {
            NSLog("回响清理没跑起来：%@", error.localizedDescription)
            return nil
        }
    }

    /// 备份成功后删 Claude 里不活跃、已备份完整的会话（设置里打开时）。dir 是 Claude 的备份（claude/）。在后台线程调用
    @discardableResult
    static func autoDeleteIfOn(_ dir: URL) -> (count: Int, bytes: Int64)? {
        guard EchoPrefs.autoDelete else { return nil }
        let list = EchoAutoDelete.candidates(source: EchoBackup.source, computerDir: dir, days: EchoPrefs.autoDeleteDays)
        guard !list.isEmpty else { return nil }
        let r = EchoAutoDelete.run(list)
        NSLog("回响自动清理：%d 个会话移到废纸篓，释放 %.1fMB，失败 %d", r.count, Double(r.bytes) / 1e6, r.failures.count)
        for f in r.failures { NSLog("回响自动删除失败：%@：%@", f.path, f.message) }
        return r.count > 0 ? (r.count, r.bytes) : nil
    }

    /// Codex 的自动清理（设置里打开时）。dir 是 Codex 的备份（codex/）。在后台线程调用
    @discardableResult
    static func autoDeleteCodexIfOn(_ dir: URL) -> (count: Int, bytes: Int64)? {
        guard EchoPrefs.autoDeleteCodex else { return nil }
        let list = EchoAutoDelete.codexCandidates(source: EchoBackup.codexSource, dir: dir, days: EchoPrefs.autoDeleteCodexDays)
        guard !list.isEmpty else { return nil }
        let r = EchoAutoDelete.run(list)
        if !r.removed.isEmpty {
            let ids = r.removed.map { EchoCodexProvider().sessionID(from: $0) }
            do { _ = try EchoCodexMove.removeThreads(ids) } catch {
                NSLog("回响自动清理 Codex 同步数据库失败：%@", error.localizedDescription)
            }
        }
        NSLog("回响自动清理 Codex：%d 个会话移到废纸篓，释放 %.1fMB，失败 %d", r.count, Double(r.bytes) / 1e6, r.failures.count)
        for f in r.failures { NSLog("回响自动清理 Codex 失败：%@：%@", f.path, f.message) }
        return r.count > 0 ? (r.count, r.bytes) : nil
    }
}
