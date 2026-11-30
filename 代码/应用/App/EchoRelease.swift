// 发版列表的规则（检查更新用，不带界面）：标签换成版本号、比新旧、读发版说明里删掉了第几步以前的转换、挑这次升到哪一版。
// 下载、提示、安装在 EchoUpdate.swift
import Foundation

enum EchoRelease {
    /// 发版标签 app-v0.13.0 → 0.13.0
    static func version(fromTag tag: String) -> String {
        var t = Substring(tag)
        if t.hasPrefix("app-") { t = t.dropFirst(4) }
        if t.hasPrefix("v") || t.hasPrefix("V") { t = t.dropFirst() }
        return String(t)
    }

    /// 按点分的数字逐段比，0.13.0 比 0.9.1 新
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// 一个发版：版本号、删掉了第几步以前的转换、安装包、说明
    struct Release: Equatable { let ver: String; let floor: Int; let zip: URL; let notes: String }

    /// 发版说明里的 <!-- echo-migrate-floor: N -->：这一版删掉了第 N 步以前的转换。没有写的（加这个之前的发版）当 0
    static func migrateFloor(_ body: String) -> Int {
        guard let r = body.range(of: #"<!--\s*echo-migrate-floor:\s*(\d+)\s*-->"#, options: .regularExpression) else { return 0 }
        return Int(body[r].filter(\.isNumber)) ?? 0
    }

    /// GitHub 发版列表 → 正式的、有安装包的发版
    static func releases(_ json: Any?) -> [Release]? {
        guard let list = json as? [[String: Any]] else { return nil }
        return list.compactMap { r in
            guard r["draft"] as? Bool != true, r["prerelease"] as? Bool != true, let tag = r["tag_name"] as? String,
                  let zip = (r["assets"] as? [[String: Any]] ?? []).first(where: { ($0["name"] as? String)?.hasSuffix(".zip") == true })?["browser_download_url"] as? String,
                  let url = URL(string: zip) else { return nil }
            let body = r["body"] as? String ?? ""
            let notes = body.replacingOccurrences(of: #"<!--[\s\S]*?-->"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            return Release(ver: version(fromTag: tag), floor: migrateFloor(body), zip: url, notes: notes)
        }
    }

    /// 这次升到哪：本机转换做到第 done 步，比本机新的发版里挑删到的不超过 done 的最新那一版（还带着本机要做的转换）。
    /// 都删过头了（本机的转换没做完，新版又都删掉了它要的那几步）时 next 是 nil，先不升。没有新版时整个是 nil
    static func pick(_ list: [Release], current: String, done: Int) -> (next: Release?, latest: Release)? {
        let newer = list.filter { isNewer($0.ver, than: current) }.sorted { isNewer($1.ver, than: $0.ver) }
        guard let latest = newer.last else { return nil }
        return (newer.last { $0.floor <= done }, latest)
    }
}
