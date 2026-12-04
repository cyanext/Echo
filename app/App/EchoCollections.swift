// 合集：几个会话按时间连起来看，存在备份目录的 合集.json（iCloud 同步，两台电脑都能看到），原文件不动。
import Foundation

struct EchoCollection: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var title: String
    /// 会话相对备份目录的路径：<电脑名>/projects/<项目目录>/<会话ID>.jsonl，两台电脑都认得
    var members: [String]
    var created = Date()
}

enum EchoCollections {
    static func url(_ root: URL) -> URL { root.appendingPathComponent("合集.json") }

    static func load(_ root: URL) -> [EchoCollection] {
        guard let d = try? Data(contentsOf: url(root)) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([EchoCollection].self, from: d)) ?? []
    }

    static func save(_ list: [EchoCollection], _ root: URL) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(list).write(to: url(root), options: .atomic)
    }

    /// 合集成员的键：备份文件相对备份目录的路径，Claude 的会话不写 claude/ 这一级（<电脑名>/projects/…）。
    /// 已有的合集.json 都是这种写法，改写法就得把各台电脑的合集转换一遍，所以不改
    static func key(_ s: EchoSession, root: URL) -> String { key(s.url, root: root) }

    /// 同上，按备份文件的位置算（会话移动后算新的键）
    static func key(_ url: URL, root: URL) -> String {
        let rel = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
        var parts = rel.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count > 2, parts[1] == Substring(EchoSource.claude.folder), parts[2] == "projects" { parts.remove(at: 1) }
        return parts.joined(separator: "/")
    }

    /// 合集里还在的会话，按开始时间排
    static func sessions(_ c: EchoCollection, in all: [EchoSession], root: URL) -> [EchoSession] {
        let byKey = Dictionary(all.map { (key($0, root: root), $0) }, uniquingKeysWith: { a, _ in a })
        return c.members.compactMap { byKey[$0] }.sorted { $0.meta.start < $1.meta.start }
    }
}

extension EchoExport {
    /// 合集：每个会话前加一条「会话」分隔，按开始时间接起来
    static func exportCollection(_ parts: [(url: URL, computer: String)], id: String, title: String) throws -> [String: Any] {
        let exported = try parts.map { try conversation($0.url, computer: $0.computer) }.sorted { $0.meta.start < $1.meta.start }
        var turns: [Any] = []
        var computers: [String] = []
        for e in exported {
            let m = e.meta
            turns.append(["role": "session", "ts": m.start, "text": m.title, "computer": m.computer])
            turns.append(contentsOf: e.webJSON()["turns"] as! [Any])
            if !computers.contains(m.computer) { computers.append(m.computer) }
        }
        let metas = exported.map(\.meta)
        let meta: [String: Any] = [
            "id": id, "title": title, "aiTitle": "", "kind": "collection", "count": exported.count,
            "cwd": metas.first?.cwd ?? "", "gitBranch": "",
            "start": metas.map(\.start).filter { !$0.isEmpty }.min() ?? "",
            "end": metas.map(\.end).max() ?? "",
            "computer": computers.joined(separator: "、"),
        ]
        return ["meta": meta, "turns": turns]
    }
}
