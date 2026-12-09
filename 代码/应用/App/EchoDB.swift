// 轻量 SQLite 封装：开库、执行、预编译语句，供 EchoIndex、EchoShared、EchoCodexMove、EchoAntigravity 共用。
import Foundation
import SQLite3

/// 很薄的一层 SQLite：开库、执行、预编译语句
final class EchoDB {
    let db: OpaquePointer
    /// create 为 false 时文件不在就报错，不新建（改别的应用的库时用）
    init(_ url: URL, readonly: Bool = false, create: Bool = true) throws {
        var p: OpaquePointer?
        let flags = readonly ? SQLITE_OPEN_READONLY : (create ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READWRITE)
        guard sqlite3_open_v2(url.path, &p, flags | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let p else {
            throw EchoDB.fail(p.map { String(cString: sqlite3_errmsg($0)) } ?? "打不开索引")
        }
        db = p
        sqlite3_busy_timeout(db, 5000)
    }
    deinit { sqlite3_close_v2(db) }

    static func fail(_ s: String) -> Error { CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: s]) }

    func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let m = err.map { String(cString: $0) } ?? "SQL 出错"
            sqlite3_free(err)
            throw EchoDB.fail(m)
        }
    }

    func prepare(_ sql: String) throws -> EchoStmt {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { throw EchoDB.fail(String(cString: sqlite3_errmsg(db))) }
        return EchoStmt(s)
    }

    /// 查询：每行回调一次
    func rows(_ sql: String, _ args: [Any?] = [], _ body: (EchoStmt) throws -> Void) throws {
        let st = try prepare(sql)
        try st.bind(args)
        while try st.step() { try body(st) }
    }

    var lastID: Int64 { sqlite3_last_insert_rowid(db) }
    var changes: Int { Int(sqlite3_changes(db)) }   // 上一条 UPDATE、DELETE 改了几行
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class EchoStmt {
    let s: OpaquePointer
    init(_ s: OpaquePointer) { self.s = s }
    deinit { sqlite3_finalize(s) }

    func bind(_ args: [Any?]) throws {
        sqlite3_reset(s)
        sqlite3_clear_bindings(s)
        for (i, a) in args.enumerated() {
            let k = Int32(i + 1)
            switch a {
            case nil: sqlite3_bind_null(s, k)
            case let v as Int: sqlite3_bind_int64(s, k, Int64(v))
            case let v as Int64: sqlite3_bind_int64(s, k, v)
            case let v as Double: sqlite3_bind_double(s, k, v)
            case let v as String: sqlite3_bind_text(s, k, v, -1, SQLITE_TRANSIENT)
            default: sqlite3_bind_text(s, k, "\(a!)", -1, SQLITE_TRANSIENT)
            }
        }
    }

    @discardableResult
    func step() throws -> Bool {
        let r = sqlite3_step(s)
        if r == SQLITE_ROW { return true }
        if r == SQLITE_DONE { return false }
        throw EchoDB.fail(String(cString: sqlite3_errmsg(sqlite3_db_handle(s))))
    }

    func run(_ args: [Any?]) throws { try bind(args); try step() }
    func int(_ i: Int32) -> Int { Int(sqlite3_column_int64(s, i)) }
    func double(_ i: Int32) -> Double { sqlite3_column_double(s, i) }
    func text(_ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
}
