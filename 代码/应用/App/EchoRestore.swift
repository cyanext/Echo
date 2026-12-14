// 恢复会话：把回响备份里的 Claude Code / Codex / Antigravity 会话写回本机，用原应用命令接着聊（规则见 CLAUDE.md「数据安全」）。
// 本机没有这个会话时新写一份；本机有、另一台电脑接着聊了而本机这份之后没动过时，用新版本替换（本机这份先移到废纸篓）；
// 两边各自接着聊过（分叉了）时不自动替换，由用户选。用于另一台电脑上的会话，或本机原会话已被清理的。那台电脑交过来的（有交接副本，EchoHandoff）用交接副本，原样；
// 没有时用备份，备份是精简过的：对话全文都在，没有思考过程，到期的工具输出是占位，密钥打码；接着聊不受影响（Claude 11-24、Codex 12-14 实测过）。
// 会话 ID 不变；回响用移动记录显示本机的文件夹。
import Foundation

enum EchoRestore {
    struct Fail: LocalizedError { var errorDescription: String? }

    /// 本机有没有这个会话（Claude 查 projects/<目录>/<id>.jsonl；Codex 查 sessions/archived_sessions；Antigravity 查 conversations/<id>.db）
    static func existing(_ id: String, app: EchoSource = .claude, source: URL? = nil) -> URL? {
        if app == .codex { return EchoCodexRestore.existing(id, origin: source ?? EchoBackup.codexSource) }
        if app == .antigravity { return EchoAntigravityRestore.existing(id, origins: source.map { [$0] } ?? EchoAntigravityProvider.allOrigins) }
        let root = source ?? EchoBackup.source
        let fm = FileManager.default
        for d in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            let u = d.appendingPathComponent(id + ".jsonl")
            if fm.fileExists(atPath: u.path) { return u }
        }
        return nil
    }

    /// 本机这份和备份这份比：按对话消息（你说的话、AI 回的话，备份里永远保留）的 uuid 比，精简不改 uuid
    enum State: Equatable {
        case missing                                  // 本机没有：新写一份
        case newer(local: URL, added: Int)            // 备份接着本机这份聊了 added 条：替换
        case upToDate(local: URL)                     // 本机这份已经包含备份里的全部对话
        case diverged(local: URL, mine: Int, theirs: Int)   // 两边各有对方没有的：mine 条只在本机，theirs 条只在备份
    }

    /// 一个会话文件里对话消息的标识（不含工具结果、系统记录、思考）。
    /// 读不了、读到一半出错就抛出来，不拿半个集合去比：空集合是任何集合的子集，会被判成「对方已经全有了」
    static func messageIDs(_ url: URL, app: EchoSource = .claude) throws -> Set<String> {
        if app == .codex { return try EchoCodexRestore.messageIDs(url) }
        if app == .antigravity { return try EchoAntigravityRestore.messageIDs(url) }
        var ids = Set<String>()
        try EchoLines.each(url) { line in
            let b = EchoLines.trim(line)
            guard EchoStorage.kind(b).isMessage, let j = RawJSON.parse(b), let u = j[RawJSON.quoted("uuid")]?.stringRaw, let id = EchoSlim.decode(u) else { return }
            ids.insert(id)
        }
        return ids
    }

    /// 恢复用哪份：那台电脑交过来的交接副本（原样，EchoHandoff）包含备份里的全部对话时用它，不然用备份
    static func from(_ s: EchoSession, root: URL = EchoPrefs.backupRoot) -> URL {
        guard let c = EchoHandoff.copy(for: s, root: root), let mine = try? messageIDs(s.url, app: s.app), let theirs = try? messageIDs(c, app: s.app) else { return s.url }
        return mine.isSubset(of: theirs) ? c : s.url
    }

    /// 哪一份读不了就抛错，这次不判断
    static func state(_ s: EchoSession, from: URL? = nil, source: URL? = nil) throws -> State {
        guard let local = existing(s.sessionId, app: s.app, source: source) else { return .missing }
        let mine = try messageIDs(local, app: s.app), theirs = try messageIDs(from ?? s.url, app: s.app)
        let onlyMine = mine.subtracting(theirs).count, onlyTheirs = theirs.subtracting(mine).count
        if onlyTheirs == 0 { return .upToDate(local: local) }
        if onlyMine == 0 { return .newer(local: local, added: onlyTheirs) }
        return .diverged(local: local, mine: onlyMine, theirs: onlyTheirs)
    }

    /// 用备份替换本机这份：先把备份复制到旁边的临时名字、核对大小（从 iCloud 取不下来、盘满了都在这一步失败，本机这份还没动），
    /// 再把本机的会话文件和同名目录移到废纸篓（trash 测试时换成直接删），临时的改名到位；位置不变，修改时间改成现在。
    /// 正在 Claude 里开着、2 分钟内还在写的不换
    static func replace(_ s: EchoSession, from: URL? = nil, local: URL, open: (String) -> Bool = { EchoMove.isOpen($0) },
                        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }, now: Date = Date()) throws {
        guard s.app.caps.canSyncLocal else { throw Fail(errorDescription: "目前不支持恢复此应用的会话") }
        if s.app == .codex {
            _ = try EchoCodexRestore.replace(s, from: from, local: local, trash: trash, now: now)
            return
        }
        if s.app == .antigravity {
            _ = try EchoAntigravityRestore.replace(s, local: local, trash: trash, now: now)
            return
        }
        if open(s.sessionId) { throw Fail(errorDescription: "此会话正在 Claude 中打开，请先关闭再恢复") }
        if EchoRename.isActive(local) { throw Fail(errorDescription: "此会话 2 分钟内还有写入，请稍后再恢复") }
        let fm = FileManager.default
        let src = from ?? s.url
        let sub = local.deletingPathExtension(), srcSub = src.deletingPathExtension()
        let (tmp, tmpSub) = try stage(src, srcSub, beside: local, id: s.sessionId)
        do {
            try trash(local)
            if fm.fileExists(atPath: sub.path) { try trash(sub) }
            if let tmpSub { try fm.moveItem(at: tmpSub, to: sub) }
            try fm.moveItem(at: tmp, to: local)
        } catch {
            for u in [tmp, tmpSub].compactMap({ $0 }) { try? fm.removeItem(at: u) }
            throw error
        }
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: local.path)
    }

    /// 把要写回本机的会话文件和同名目录先复制成目的地旁边的临时名字（以「.」开头，Claude Code 不认），核对会话文件的大小。
    /// 复制失败时清掉临时的再抛错。返回两个临时位置（没有同名目录时第二个是 nil）
    private static func stage(_ src: URL, _ srcSub: URL, beside dest: URL, id: String) throws -> (URL, URL?) {
        let fm = FileManager.default
        let dir = dest.deletingLastPathComponent()
        let tmp = dir.appendingPathComponent(".\(id).jsonl.echo-tmp"), tmpSub = dir.appendingPathComponent(".\(id).echo-tmp")
        for u in [tmp, tmpSub] { try? fm.removeItem(at: u) }
        do {
            let hasSub = fm.fileExists(atPath: srcSub.path)
            if hasSub { try fm.copyItem(at: srcSub, to: tmpSub) }
            try fm.copyItem(at: src, to: tmp)
            let a = try fm.attributesOfItem(atPath: src.path)[.size] as? Int64, b = try fm.attributesOfItem(atPath: tmp.path)[.size] as? Int64
            guard a == b else { throw Fail(errorDescription: "复制会话没有完成，请重试") }
            return (tmp, hasSub ? tmpSub : nil)
        } catch {
            for u in [tmp, tmpSub] { try? fm.removeItem(at: u) }
            throw error
        }
    }

    /// 本机对应的文件夹：原路径在本机就用它；把另一台电脑的主目录换成本机的再找；再按文件夹名找（EchoDirMove.guess）。都没有返回 nil，让用户选
    static func guessFolder(_ cwd: String, home: String = NSHomeDirectory(), spotlight: Bool = true) -> String? {
        let fm = FileManager.default
        func isDir(_ p: String) -> Bool { var d: ObjCBool = false; return fm.fileExists(atPath: p, isDirectory: &d) && d.boolValue }
        guard cwd.hasPrefix("/") else { return nil }
        if isDir(cwd) { return cwd }
        var mapped = cwd
        let parts = cwd.split(separator: "/")
        if parts.count >= 2, parts[0] == "Users" { mapped = ([home] + parts.dropFirst(2).map(String.init)).joined(separator: "/") }
        if isDir(mapped) { return mapped }
        return EchoDirMove.guess(mapped, spotlight: spotlight)?.path
    }

    /// 写回本机：Claude 写到 <source>/<文件夹编码>/<会话ID>.jsonl（同名目录一起），Codex 写到 ~/.codex/sessions/YYYY/MM/DD/<文件名>.jsonl（并同步 state_5.sqlite）；
    /// 修改时间改成现在，免得被当成很久没用、又被自动清理；记一条移动记录，回响显示本机的文件夹。返回写好的会话文件
    @discardableResult
    static func restore(_ s: EchoSession, from: URL? = nil, to dir: String, source: URL? = nil, claudeDir: URL = EchoPrefs.claudeDir, now: Date = Date()) throws -> URL {
        guard s.app.caps.canSyncLocal else { throw Fail(errorDescription: "目前不支持恢复此应用的会话") }
        if s.app == .codex {
            return try EchoCodexRestore.restore(s, from: from, to: dir, origin: source ?? EchoBackup.codexSource, codexDir: EchoPrefs.codexDir, now: now)
        }
        if s.app == .antigravity {
            return try EchoAntigravityRestore.restore(s, to: dir, origin: source ?? EchoAntigravityProvider.cliOrigin, origins: source.map { [$0] } ?? EchoAntigravityProvider.allOrigins, agyDir: EchoPrefs.antigravityDir, now: now)
        }
        let srcRoot = source ?? EchoBackup.source
        if let u = existing(s.sessionId, source: srcRoot) {
            throw Fail(errorDescription: "本机已有此会话（\(u.deletingLastPathComponent().lastPathComponent)），不再新写一份")
        }
        let fm = FileManager.default
        let dir = EchoPath.resolve(dir)   // 按真实路径算目录名，和 Claude Code 一样（移动也是）
        let name = EchoMove.projectDirName(dir)
        guard name.count <= 200 else { throw Fail(errorDescription: "文件夹路径过长，Claude Code 无法识别") }
        let dest = srcRoot.appendingPathComponent(name)
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        let file = dest.appendingPathComponent(s.sessionId + ".jsonl")
        let src = from ?? s.url
        let sub = src.deletingPathExtension(), subDest = dest.appendingPathComponent(s.sessionId)
        // 先复制成临时名字再改名：复制到一半失败不会留下半个同名目录
        let (tmp, tmpSub) = try stage(src, sub, beside: file, id: s.sessionId)
        do {
            if let tmpSub {
                if fm.fileExists(atPath: subDest.path) { try fm.removeItem(at: tmpSub) }   // 本机还留着这个会话的同名目录（会话文件没了）：用本机的
                else { try fm.moveItem(at: tmpSub, to: subDest) }
            }
            try fm.moveItem(at: tmp, to: file)
        } catch {
            for u in [tmp, tmpSub].compactMap({ $0 }) { try? fm.removeItem(at: u) }
            throw error
        }
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        try fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)   // 新电脑还没备份过时没有这个文件夹
        try EchoMoved.add([s.sessionId: dir], claudeDir)
        return file
    }
}
