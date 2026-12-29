import Foundation
import SQLite3

/// One reply from Claude, as Claude Code writes it to a transcript.
struct UsageRecord {
    struct Tokens { var input = 0, output = 0, read = 0, write = 0, writeHour = 0, searches = 0, fast = false, us = false }
    let key: String, at: Double, model: String, folder: String, session: String, subagent: Bool, tokens: Tokens

    private struct Line: Decodable {
        struct Message: Decodable { let id: String?; let model: String?; let usage: Usage? }
        struct Usage: Decodable {
            struct Cache: Decodable { let ephemeral_1h_input_tokens: Int? }
            struct Server: Decodable { let web_search_requests: Int? }
            let input_tokens: Int?, output_tokens: Int?, cache_read_input_tokens: Int?, cache_creation_input_tokens: Int?
            let cache_creation: Cache?, server_tool_use: Server?, speed: String?, inference_geo: String?
        }
        let type: String?, requestId: String?, uuid: String?, timestamp: String?, cwd: String?, sessionId: String?, isSidechain: Bool?, message: Message?
    }

    init?(line: Data) {
        guard let l = try? JSONDecoder().decode(Line.self, from: line), l.type == "assistant", let m = l.message, let u = m.usage,
              let model = m.model, model != "<synthetic>", let id = m.id ?? l.uuid, let t = l.timestamp, let at = Self.date(t) else { return nil }
        key = "\(l.requestId ?? "")|\(id)"
        self.at = at
        self.model = Pricing.short(model)
        folder = l.cwd ?? ""
        session = l.sessionId ?? ""
        subagent = l.isSidechain ?? false
        tokens = Tokens(input: u.input_tokens ?? 0, output: u.output_tokens ?? 0, read: u.cache_read_input_tokens ?? 0,
                        write: u.cache_creation_input_tokens ?? 0, writeHour: u.cache_creation?.ephemeral_1h_input_tokens ?? 0,
                        searches: u.server_tool_use?.web_search_requests ?? 0, fast: u.speed == "fast", us: u.inference_geo == "us")
    }

    private static let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle()
    private static func date(_ s: String) -> Double? { ((try? format.parse(s)) ?? (try? plain.parse(s)))?.timeIntervalSince1970 }
}

/// Usage of one session with one model in the chosen period.
struct UsageRow: Equatable {
    var folder: String, session: String, model: String, subagent: Bool
    var cost: Double, tokens: Int, unpriced: Bool, last: Double
}

/// Keeps the numbers (never the text) of the last 30 days of Claude Code transcripts in a small database, so
/// that each scan only reads what was added since the last one.
final class UsageLog {
    static let days = 31.0
    private var db: OpaquePointer?
    private let root: String

    init?(database: String, transcripts: String) {
        root = transcripts
        try? FileManager.default.createDirectory(atPath: (database as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        guard sqlite3_open(database, &db) == SQLITE_OK else { sqlite3_close(db); return nil }
        sqlite3_busy_timeout(db, 5000)
        run("PRAGMA journal_mode=WAL"); run("PRAGMA synchronous=NORMAL")
        var version: Int32 = 0
        query("PRAGMA user_version") { version = sqlite3_column_int($0, 0) }
        if version != Pricing.version {
            for t in ["files", "events", "titles"] { run("DROP TABLE IF EXISTS \(t)") }
            run("PRAGMA user_version=\(Pricing.version)")
        }
        run("CREATE TABLE IF NOT EXISTS files(path TEXT PRIMARY KEY, offset INTEGER)")
        run("CREATE TABLE IF NOT EXISTS events(key TEXT PRIMARY KEY, at REAL, model TEXT, folder TEXT, session TEXT, subagent INTEGER, tokens INTEGER, cost REAL) WITHOUT ROWID")
        run("CREATE INDEX IF NOT EXISTS events_at ON events(at)")
        run("CREATE TABLE IF NOT EXISTS titles(session TEXT PRIMARY KEY, title TEXT)")
    }

    deinit { prepared.values.forEach { sqlite3_finalize($0) }; sqlite3_close(db) }

    /// Reads new lines of every transcript changed in the last 31 days. `progress` gets 0...1.
    func scan(progress: (Double) -> Void = { _ in }) {
        let since = Date().timeIntervalSince1970 - Self.days * 86400
        var offsets: [String: Int] = [:]
        query("SELECT path, offset FROM files") { offsets[Self.text($0, 0)] = Int(sqlite3_column_int64($0, 1)) }
        var todo: [(path: String, from: Int, size: Int)] = []
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        if let en = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: keys) {
            for case let u as URL in en where u.pathExtension == "jsonl" {
                guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, let size = v.fileSize,
                      (v.contentModificationDate?.timeIntervalSince1970 ?? 0) > since else { continue }
                let old = offsets[u.path] ?? 0
                if size != old { todo.append((u.path, size < old ? 0 : old, size)) }
            }
        }
        let total = max(1, todo.reduce(0) { $0 + $1.size - $1.from })
        var done = 0
        for f in todo {
            autoreleasepool { read(f.path, from: f.from, since: since) }
            done += f.size - f.from
            progress(Double(done) / Double(total))
        }
        run("DELETE FROM events WHERE at < \(since)")
    }

    private static let usageMark = Array("\"usage\"".utf8), titleMark = Array("\"custom-title\"".utf8)
    private struct Title: Decodable { let type: String?; let customTitle: String?; let sessionId: String? }

    private func read(_ path: String, from: Int, since: Double) {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped), data.count > from else { return }
        run("BEGIN")
        var end = from
        data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            guard let base = b.baseAddress else { return }
            // An unfinished last line stays unread until the next scan.
            while end < b.count, let nl = memchr(base + end, 0x0A, b.count - end) {
                let start = base + end, n = nl - UnsafeMutableRawPointer(mutating: start)
                end += n + 1
                guard n > 40 else { continue }
                func has(_ m: [UInt8], within: Int) -> Bool { memmem(start, min(n, within), m, m.count) != nil }
                func line() -> Data { Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: start), count: n, deallocator: .none) }
                if n < 2000, has(Self.titleMark, within: n) {
                    if let t = try? JSONDecoder().decode(Title.self, from: line()), t.type == "custom-title", let s = t.sessionId, let c = t.customTitle {
                        write("INSERT INTO titles VALUES(?,?) ON CONFLICT(session) DO UPDATE SET title=excluded.title", [s, c])
                    }
                } else if has(Self.usageMark, within: n), let r = UsageRecord(line: line()), r.at >= since {
                    let t = r.tokens, cost = Pricing.cost(r.model, t)
                    // A reply is written once per content block, and again in a forked session. The fullest count is kept.
                    write("""
                        INSERT INTO events VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(key) DO UPDATE SET tokens=excluded.tokens, cost=excluded.cost
                        WHERE excluded.tokens > tokens
                        """, [r.key, r.at, r.model, r.folder, r.session, r.subagent ? 1 : 0, t.input + t.output + t.read + t.write, cost])
                }
            }
        }
        write("INSERT INTO files VALUES(?,?) ON CONFLICT(path) DO UPDATE SET offset=excluded.offset", [path, end])
        run("COMMIT")
    }

    func rows(since: Date) -> [UsageRow] {
        var out: [UsageRow] = []
        query("""
            SELECT folder, session, model, subagent, SUM(COALESCE(cost,0)), SUM(tokens), SUM(cost IS NULL), MAX(at)
            FROM events WHERE at >= \(since.timeIntervalSince1970) GROUP BY 1,2,3,4
            """) {
            out.append(UsageRow(folder: Self.text($0, 0), session: Self.text($0, 1), model: Self.text($0, 2), subagent: sqlite3_column_int($0, 3) == 1,
                                cost: sqlite3_column_double($0, 4), tokens: Int(sqlite3_column_int64($0, 5)), unpriced: sqlite3_column_int($0, 6) > 0,
                                last: sqlite3_column_double($0, 7)))
        }
        return out
    }

    /// The end of the 5-hour window that is running now. A window starts with the first use after the one
    /// before it ended, rounded down to 10 minutes. Use outside Claude Code on this Mac is not seen here.
    func sessionEnd(now: Date = Date()) -> Date? {
        var end = 0.0
        query("SELECT at FROM events WHERE at <= \(now.timeIntervalSince1970) ORDER BY at") {
            let at = sqlite3_column_double($0, 0)
            if at >= end { end = (at / 600).rounded(.down) * 600 + 5 * 3600 }
        }
        return end > now.timeIntervalSince1970 ? Date(timeIntervalSince1970: end) : nil
    }

    func titles() -> [String: String] {
        var out: [String: String] = [:]
        query("SELECT session, title FROM titles") { out[Self.text($0, 0)] = Self.text($0, 1) }
        return out
    }

    // MARK: SQLite

    private var prepared: [String: OpaquePointer] = [:]
    private static func text(_ s: OpaquePointer, _ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
    private func run(_ sql: String) { sqlite3_exec(db, sql, nil, nil, nil) }

    private func query(_ sql: String, _ row: (OpaquePointer) -> Void) {
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, let s else { return }
        while sqlite3_step(s) == SQLITE_ROW { row(s) }
        sqlite3_finalize(s)
    }

    private func write(_ sql: String, _ values: [Any?]) {
        if prepared[sql] == nil {
            var s: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK else { return }
            prepared[sql] = s
        }
        guard let s = prepared[sql] else { return }
        for (i, v) in values.enumerated() {
            let n = Int32(i + 1)
            switch v {
            case let x as String: sqlite3_bind_text(s, n, x, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            case let x as Int: sqlite3_bind_int64(s, n, Int64(x))
            case let x as Double: sqlite3_bind_double(s, n, x)
            default: sqlite3_bind_null(s, n)
            }
        }
        sqlite3_step(s)
        sqlite3_reset(s)
    }
}
