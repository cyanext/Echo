// 删除：用户删除、自动清理非活跃会话、关闭 Claude 的自动清理。规则见 CLAUDE.md「数据安全」。
import Foundation

/// Claude 会话的同名目录（子代理、长工具输出），确实是目录才算：Codex 的 x.jsonl.zst 去掉扩展名是 x.jsonl，不能当成目录删
func sameNameDir(_ f: URL) -> URL? {
    var isDir: ObjCBool = false
    let dir = f.deletingPathExtension()
    return FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue ? dir : nil
}

/// 删除：原会话和备份一起移到废纸篓（能放回）。会话文件和同名目录（子代理、长工具输出）一起移，备份记录里去掉。
/// 只删本机的会话；2 分钟内还在写的不删。
enum EchoDelete {
    struct Paths {
        var original: URL?         // ~/.claude/projects/<项目目录>/<会话ID>.jsonl；原会话已不在（清理了、在另一台电脑上）是 nil，只删备份
        var backup: URL            // 备份/<电脑名>/claude/projects/<项目目录>/<会话ID>.jsonl
        var record: URL?           // 这台电脑的备份记录；另一台电脑的会话不改它的备份记录
        var rel: String            // 备份记录里的键：<项目目录>/<会话ID>.jsonl；Codex 是相对 ~/.codex 的原路径（原会话不在时按文件名找）
    }

    static func paths(for s: EchoSession) -> Paths {
        let orig = EchoRename.originalURL(for: s), mine = s.computer == EchoPrefs.computerName
        switch s.app {
        case .codex:   // 备份在 codex/sessions/年/月/日/，备份记录在 codex/
            let codexDir = s.url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            let rel = orig.map { String($0.standardizedFileURL.path.dropFirst(s.app.origin.standardizedFileURL.path.count + 1)) } ?? s.url.lastPathComponent
            return Paths(original: orig, backup: s.url, record: mine ? codexDir.appendingPathComponent("备份记录.json") : nil, rel: rel)
        case .claude:   // 备份在 claude/projects/<项目目录>/
            let rel = s.url.deletingLastPathComponent().lastPathComponent + "/" + s.url.lastPathComponent
            let record = s.url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("备份记录.json")
            return Paths(original: orig, backup: s.url, record: mine ? record : nil, rel: rel)
        }
    }

    /// remove 默认移到废纸篓，测试时换成移到临时目录。原会话在就和备份一起移走，不在就只移备份。
    /// 原会话 2 分钟内还在写、正在 Claude 里开着的不删：开着的会话删掉后 Claude 再写，会在原位置生成一个只有后半段的文件
    static func trash(_ p: Paths, open: (String) -> Bool = { EchoMove.isOpen($0) },
                      remove: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        let fm = FileManager.default
        if let o = p.original, EchoRename.isActive(o) {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "会话仍在进行，请结束后再删除"])
        }
        if let o = p.original, open(o.deletingPathExtension().lastPathComponent) {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "会话正在 Claude 中打开，请先退出再删除"])
        }
        for f in [p.original, p.backup].compactMap({ $0 }) {
            if fm.fileExists(atPath: f.path) { try remove(f) }
            if let dir = sameNameDir(f) { try remove(dir) }
        }
        guard let rp = p.record else { return }
        var r = EchoBackupRecord.load(rp)
        let prefix = (p.rel as NSString).deletingPathExtension + "/"   // 同名目录里的文件（Claude 的子代理记录）
        let name = p.backup.lastPathComponent                           // Codex 原会话不在时，按文件名（去掉 .zst）对
        r.files = r.files.filter { k, _ in
            k != p.rel && !k.hasPrefix(prefix) && !(k.contains("rollout-") && (k as NSString).lastPathComponent.replacingOccurrences(of: ".zst", with: "") == name)
        }
        try? r.save(rp)
    }
}

/// 自动删除 Claude 里不活跃的会话（规则见 CLAUDE.md「数据安全」）：设置里打开时，备份成功后挑出
/// 超过期限没改过、备份完整（备份记录里的大小和时间与原文件一致，同名目录里的文件也是）、没在 Claude 里开着、2 分钟内没写的，
/// 把原会话文件和同名目录移进废纸篓。备份不动，回响里照样能看。
enum EchoAutoDelete {
    struct Candidate { let original: URL; let rel: String; let bytes: Int64 }

    /// source 是 ~/.claude/projects，computerDir 是 Claude 的备份（备份/<电脑名>/claude/）。open 测试时替换
    static func candidates(source: URL, computerDir: URL, days: Int, now: Date = Date(),
                           open: (String) -> Bool = { EchoMove.isOpen($0) }) -> [Candidate] {
        let fm = FileManager.default
        let record = EchoBackupRecord.load(computerDir.appendingPathComponent("备份记录.json"))
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        func stamp(_ u: URL) -> (EchoFileStamp, Date)? {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, let m = v.contentModificationDate else { return nil }
            return (EchoFileStamp(size: Int64(v.fileSize ?? 0), mtime: m.timeIntervalSince1970), m)
        }
        func backedUp(_ u: URL, _ rel: String) -> Bool {
            guard let (s, _) = stamp(u), record.files[rel] == s else { return false }
            return fm.fileExists(atPath: computerDir.appendingPathComponent("projects").appendingPathComponent(rel).path)
        }
        var out: [Candidate] = []
        for p in (try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
            for f in (try? fm.contentsOfDirectory(at: p, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)) ?? [] where f.pathExtension == "jsonl" {
                let rel = p.lastPathComponent + "/" + f.lastPathComponent
                guard let (s, m) = stamp(f), now.timeIntervalSince(m) > Double(days) * 86400, !EchoRename.isActive(f), backedUp(f, rel) else { continue }
                // 同名目录（子代理记录等）：要备份的文件也得都备份好了，也算没改过
                var bytes = s.size, ok = true
                let dir = f.deletingPathExtension()
                if let en = fm.enumerator(at: dir, includingPropertiesForKeys: keys) {
                    for case let x as URL in en {
                        guard let (xs, xm) = stamp(x) else { continue }
                        bytes += xs.size
                        let xrel = rel.dropLast(6) + "/" + String(x.standardizedFileURL.path.dropFirst(dir.standardizedFileURL.path.count + 1))
                        if now.timeIntervalSince(xm) <= Double(days) * 86400 { ok = false; break }
                        if EchoBackupRule.action(for: String(xrel)) != .skip, !backedUp(x, String(xrel)) { ok = false; break }
                    }
                }
                guard ok, !open(String(f.lastPathComponent.dropLast(6))) else { continue }
                out.append(Candidate(original: f, rel: rel, bytes: bytes))
            }
        }
        return out.sorted { $0.rel < $1.rel }
    }

    /// Codex：超过期限没改过、备份完整（备份记录里的大小和时间与原文件一致、备份文件在）、2 分钟内没写的会话文件。
    /// 只挪会话文件本身（.jsonl 或 .jsonl.zst），Codex 的 session_index、数据库不动。source 是 ~/.codex，dir 是 Codex 的备份（codex/）
    static func codexCandidates(source: URL, dir: URL, days: Int, now: Date = Date()) -> [Candidate] {
        let fm = FileManager.default
        let record = EchoBackupRecord.load(dir.appendingPathComponent("备份记录.json"))
        return EchoBackup.codexItems(source).filter { it in
            guard it.out.hasPrefix("sessions/"), record.files[it.rel] == it.stamp,
                  now.timeIntervalSince1970 - it.stamp.mtime > Double(days) * 86400,
                  fm.fileExists(atPath: dir.appendingPathComponent(it.out).path), !EchoRename.isActive(it.url) else { return false }
            return true
        }.map { Candidate(original: $0.url, rel: $0.rel, bytes: $0.stamp.size) }.sorted { $0.rel < $1.rel }
    }

    /// 移进废纸篓；remove 测试时换成移到临时目录。返回删了几个、腾出多少、哪些没删成。
    /// 名单是之前出的，名单长时轮到后面的已经过了一阵：每个动手前再查一遍，这期间又写了、又打开了的跳过，下次再看
    static func run(_ list: [Candidate], open: (String) -> Bool = { EchoMove.isOpen($0) },
                    remove: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) })
        -> (count: Int, bytes: Int64, failures: [(path: String, message: String)]) {
        var count = 0, bytes: Int64 = 0, failures: [(String, String)] = []
        for c in list {
            if EchoRename.isActive(c.original) || open(c.original.deletingPathExtension().lastPathComponent) { continue }
            do {
                try remove(c.original)
                if let dir = sameNameDir(c.original) { try remove(dir) }
                count += 1
                bytes += c.bytes
            } catch {
                failures.append((c.rel, error.localizedDescription))
            }
        }
        return (count, bytes, failures)
    }
}

/// Claude Code 自己的清理：~/.claude/settings.json 的 cleanupPeriodDays（没写是 30 天），到期直接删、不看回响备份好没有。
/// 「关闭」就是改成 36500：只改这一项的数值（没有就加在开头），其余内容一字不动
enum EchoClaudeSettings {
    static var url: URL { EchoBackup.source.deletingLastPathComponent().appendingPathComponent("settings.json") }
    static let off = 36500

    static func cleanupDays(_ url: URL = url) -> Int {
        let d = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return (d?["cleanupPeriodDays"] as? NSNumber)?.intValue ?? 30
    }

    static func setCleanupDays(_ days: Int, url: URL = url) throws {
        let fm = FileManager.default
        var text = fm.fileExists(atPath: url.path) ? try String(contentsOf: url, encoding: .utf8) : ""
        if text.trimmed.isEmpty { text = "{\n  \"cleanupPeriodDays\": \(days)\n}\n" }
        else if let r = text.range(of: #""cleanupPeriodDays"\s*:\s*-?[0-9.]+"#, options: .regularExpression) {
            text.replaceSubrange(r, with: "\"cleanupPeriodDays\": \(days)")
        } else {
            guard let open = text.firstIndex(of: "{") else { throw EchoMove.fail("settings.json 格式不符，未修改") }
            let rest = text[text.index(after: open)...]
            let empty = rest.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("}")
            // 照下一行的缩进写；对象是空的就不加逗号
            let indent = rest.hasPrefix("\n") ? String(rest.dropFirst().prefix { $0 == " " || $0 == "\t" }) : ""
            let item = rest.hasPrefix("\n") ? "\n\(indent.isEmpty ? "  " : indent)\"cleanupPeriodDays\": \(days)" : "\"cleanupPeriodDays\": \(days)"
            text.insert(contentsOf: item + (empty ? "" : (rest.hasPrefix("\n") ? "," : ", ")), at: text.index(after: open))
        }
        // 改完必须还是合法的 JSON、值对了才写
        guard let o = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              (o["cleanupPeriodDays"] as? NSNumber)?.intValue == days else { throw EchoMove.fail("修改后的 settings.json 不是合法的 JSON，未修改") }
        try Data(text.utf8).write(to: url, options: .atomic)
    }
}
