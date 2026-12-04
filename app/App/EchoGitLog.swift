// 提交记录进备份：每次备份时只读地读本机仓库的提交记录，写进 回响备份/<电脑名>/git/，一个仓库一个文件；
// 整理总览时各台电脑的记录按提交号合并，另一台电脑上提交、本机没拉取的，本机没有的仓库里的，挪走了的仓库里的都算得上
import Foundation

enum EchoGitLog {
    /// 一次提交：提交号、时间、说明第一行（打过码）、增行、删行、改到的文件（相对仓库根）
    struct Item: Codable, Equatable { var h: String; var d: String; var s: String; var a: Int; var r: Int; var f: [String] }
    /// 一个仓库的记录。root：仓库第一次提交的提交号，两台电脑上路径不同也认得出是同一个；远端地址不记
    struct Record: Codable { var root: String; var project: String; var path: String; var updated: String; var commits: [Item] }

    static func dir(_ computerDir: URL) -> URL { computerDir.appendingPathComponent("git") }
    static func file(_ computerDir: URL, root: String) -> URL { dir(computerDir).appendingPathComponent(String(root.prefix(12)) + ".json") }

    /// 记录范围：最近半年（从这天 0 点起）
    static func halfYear(_ now: Date = Date()) -> String {
        EchoTime.formatted(Calendar.current.date(byAdding: .month, value: -6, to: now)!, "yyyy-MM-dd")
    }

    /// 仓库的身份：HEAD 能追到的根提交里最小的那个；空仓库没有
    static func root(_ repo: String) -> String? {
        let out = EchoStats.git(["-C", repo, "rev-list", "--max-parents=0", "HEAD"])
        return out.split(separator: "\n").map(String.init).filter { !$0.isEmpty }.min()
    }

    /// 从 since 起的提交（不含合并提交），只读
    static func log(_ repo: String, since: String) -> String {
        EchoStats.git(["-c", "core.quotePath=false", "-C", repo, "log", "--all", "--no-merges", "--since=\(since) 00:00:00", "--date=iso-strict",
                       "--pretty=format:%x1e%H%x1f%aI%x1f%s", "--numstat"])
    }

    /// git log 的输出 → 提交，改到的文件相对仓库根
    static func parse(_ log: String) -> [Item] {
        var out: [Item] = [], seen = Set<String>()
        for rec in log.split(separator: "\u{1e}") {
            let lines = rec.split(separator: "\n", omittingEmptySubsequences: true)
            guard let head = lines.first else { continue }
            let f = head.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3, seen.insert(f[0]).inserted else { continue }
            var c = Item(h: f[0], d: f[1], s: f[2], a: 0, r: 0, f: [])
            for l in lines.dropFirst() {
                let n = l.split(separator: "\t", maxSplits: 2).map(String.init)
                guard n.count == 3 else { continue }
                c.a += Int(n[0]) ?? 0
                c.r += Int(n[1]) ?? 0
                c.f.append(n[2])
            }
            out.append(c)
        }
        return out
    }

    /// 说明按写备份的打码规则过一遍
    static func masked(_ s: String) -> String {
        EchoSecrets.mask(Array(s.utf8)).map { String(decoding: $0, as: UTF8.self) } ?? s
    }

    /// 本机要记的仓库：本机会话所在文件夹的仓库，加上会话里提交过的文件夹所在的仓库（分支工作区算主目录）。
    /// 文件夹不在仓库里时算它下面两层里的仓库（和总览同一套，EchoStats.reposBelow）
    static func repos(_ dirs: Set<String>) -> [String] {
        let live = Set(dirs.compactMap(EchoStats.liveDir)).sorted()
        var tops = [[String]](repeating: [], count: live.count)
        tops.withUnsafeMutableBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: live.count) { i in
                let common = EchoStats.git(["-C", live[i], "rev-parse", "--path-format=absolute", "--git-common-dir"]).trimmingCharacters(in: .whitespacesAndNewlines)
                if common.hasSuffix("/.git") { buf[i] = [String(common.dropLast(5))]; return }
                let top = EchoStats.git(["-C", live[i], "rev-parse", "--show-toplevel"]).trimmingCharacters(in: .whitespacesAndNewlines)
                buf[i] = top.isEmpty ? EchoStats.reposBelow(live[i]) : [top]
            }
        }
        return Set(tops.joined()).sorted()
    }

    /// 这台电脑要看的文件夹：本机会话的文件夹，和本机会话里提交时所在的文件夹
    static func dirs(_ sessions: [EchoSession], computer: String = EchoPrefs.computerName) -> Set<String> {
        let mine = sessions.filter { $0.computer == computer }
        let made = EchoIndex.sessionCommits()
        var out = Set(mine.map(\.meta.cwd).filter { !$0.isEmpty })
        for s in mine { for c in made[s.id] ?? [] where !c.dir.isEmpty { out.insert(c.dir) } }
        return out
    }

    /// 临时文件夹里的仓库（试验用的克隆、测试用的副本）不记
    static func isTemp(_ path: String) -> Bool {
        ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"].contains { path.hasPrefix($0) } || path.hasPrefix(NSTemporaryDirectory())
    }

    /// 写这台电脑的记录：每个仓库最近半年整个按现在的仓库重写（合并、改写掉的提交随之去掉），半年以前的留着；
    /// 仓库已不在本机的，记录文件原样留着。同一个仓库本机有几份（克隆了几处）时合起来写一个文件，路径取最短的。
    /// 各分支指向的提交和起始日期都没变的仓库不重写。返回写了几个仓库
    @discardableResult
    static func write(_ dirs: Set<String>, computerDir: URL = EchoPrefs.computerDir, now: Date = Date(), keepTemp: Bool = false) -> Int {
        let all = repos(dirs).filter { keepTemp || !isTemp($0) }, since = halfYear(now)
        // 先认出每个仓库是哪个（第一次提交）和各分支指向的提交，同一个仓库的几份合在一起
        var ids = [(root: String, refs: String)?](repeating: nil, count: all.count)
        ids.withUnsafeMutableBufferPointer { buf in
            DispatchQueue.concurrentPerform(iterations: all.count) { i in
                guard let root = root(all[i]) else { return }
                buf[i] = (root, EchoStats.git(["-C", all[i], "rev-parse", "--all"]))
            }
        }
        var groups: [String: [(path: String, refs: String)]] = [:]
        for (i, p) in all.enumerated() { if let id = ids[i] { groups[id.root, default: []].append((p, id.refs)) } }
        let roots = groups.keys.sorted()
        let cacheURL = EchoLibrary.supportDir.appendingPathComponent("提交记录缓存.json")
        let cache = (try? Data(contentsOf: cacheURL)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        var keys = [String](repeating: "", count: roots.count), wrote = [Bool](repeating: false, count: roots.count)
        try? FileManager.default.createDirectory(at: dir(computerDir), withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: now)
        keys.withUnsafeMutableBufferPointer { kb in
            wrote.withUnsafeMutableBufferPointer { wb in
                DispatchQueue.concurrentPerform(iterations: roots.count) { i in
                    let root = roots[i], copies = groups[root]!.sorted { ($0.path.count, $0.path) < ($1.path.count, $1.path) }
                    let key = ([since, computerDir.path] + copies.map { $0.path + "\n" + $0.refs }).joined(separator: "\n")
                    let url = file(computerDir, root: root)
                    if cache[root] == key, FileManager.default.fileExists(atPath: url.path) { kb[i] = key; return }
                    if EchoCloud.isPlaceholder(url.path) { EchoCloud.download([url.path]); return }   // 旧记录还在云端：下完下次再写，免得丢了半年以前的
                    var fresh: [Item] = [], have = Set<String>()
                    for c in copies { for x in parse(log(c.path, since: since)) where have.insert(x.h).inserted { var x = x; x.s = masked(x.s); fresh.append(x) } }
                    let old = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Record.self, from: $0) }?.commits ?? []
                    let kept = old.filter { !have.contains($0.h) && String($0.d.prefix(10)) < since }
                    let rec = Record(root: root, project: EchoStats.project(copies[0].path), path: copies[0].path, updated: stamp,
                                     commits: (fresh + kept).sorted { $0.d > $1.d })
                    let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
                    guard let data = try? enc.encode(rec), (try? data.write(to: url, options: .atomic)) != nil else { return }
                    kb[i] = key; wb[i] = true
                }
            }
        }
        var next = cache
        for (i, r) in roots.enumerated() where !keys[i].isEmpty { next[r] = keys[i] }
        if let d = try? JSONEncoder().encode(next) { try? d.write(to: cacheURL, options: .atomic) }
        return wrote.filter { $0 }.count
    }

    /// 各台电脑的记录（含本机的）。skipCloud：只在 iCloud 云端的这次不读，记进 waiting 并叫 iCloud 下载
    static func loadAll(_ backupRoot: URL, skipCloud: Bool = false) -> (records: [(computer: String, record: Record)], waiting: [String]) {
        let fm = FileManager.default
        var out: [(String, Record)] = [], waiting: [String] = []
        for c in (try? fm.contentsOfDirectory(at: backupRoot, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
            let d = dir(c)
            for f in (try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] where f.pathExtension == "json" {
                if skipCloud, EchoCloud.isPlaceholder(f.path) { waiting.append(f.path); continue }
                guard let data = try? Data(contentsOf: f), let r = try? JSONDecoder().decode(Record.self, from: data) else { continue }
                out.append((c.lastPathComponent, r))
            }
        }
        if !waiting.isEmpty { EchoCloud.download(waiting) }
        return (out, waiting)
    }
}
