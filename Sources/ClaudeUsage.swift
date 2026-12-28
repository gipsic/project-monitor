import Foundation

struct ClaudeLimit: Identifiable, Equatable {
    let id: String
    let label: String
    let used: Double          // percent
    let resetsAt: Date?
    let runsOutAt: Date?      // set when the current pace reaches the limit before the reset
    let stale: Bool
    var pace: Double? = nil   // percent of the window that has passed

    /// Points used ahead of (positive) or behind (negative) an even spend over the window.
    var lead: Int? { pace.map { Int((used - $0).rounded()) } }
}

/// Reads limits and usage from claude-usage (https://github.com/gipsic/claude-usage), when it is running on this Mac.
final class ClaudeUsage {
    struct State { var running = false; var limits: [ClaudeLimit] = []; var costByFolder: [String: Double] = [:] }

    static var port: Int { let p = UserDefaults.standard.integer(forKey: "claudeUsagePort"); return p > 0 ? p : 4778 }
    static var dashboard: URL { URL(string: "http://localhost:\(port)/")! }

    private let base: URL
    private let queue = DispatchQueue(label: "claude.usage", qos: .utility)
    private let lock = NSLock()
    private var state = State()
    private var busy = false
    private var lastPoll = Date.distantPast
    private var folders: [String: String] = [:]      // session id -> folder where it started
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 10
        return URLSession(configuration: c)
    }()

    init(base: URL = ClaudeUsage.dashboard) { self.base = base }

    func current() -> State { lock.lock(); defer { lock.unlock() }; return state }

    func poll() {
        lock.lock()
        let skip = busy || Date().timeIntervalSince(lastPoll) < 30
        if !skip { busy = true; lastPoll = Date() }
        lock.unlock()
        guard !skip else { return }
        queue.async { [self] in
            let s = read()
            lock.lock(); state = s; busy = false; lock.unlock()
        }
    }

    func read() -> State {
        struct Account: Decodable { let id: String; let label: String?; let configDir: String? }
        struct Window: Decodable {
            let label: String?; let utilization: Double?; let resetsAt: Double?; let exhaustAt: Double?; let stale: Bool?; let pace: Double?
        }
        struct Limits: Decodable { let windows: [String: Window] }
        struct Row: Decodable { let name: String; let cost: Double }

        guard let accounts: [Account] = get("api/accounts") else { return State() }
        var out = State(running: true)
        for a in accounts {
            let account = URLQueryItem(name: "account", value: a.id)
            if let l: Limits = get("api/limits", [account]) {
                for (key, w) in l.windows.sorted(by: { Self.order($0.key) < Self.order($1.key) }) {
                    guard let used = w.utilization else { continue }
                    let name = w.label ?? key
                    out.limits.append(ClaudeLimit(id: "\(a.id)/\(key)", label: accounts.count > 1 ? "\(a.label ?? a.id): \(name)" : name,
                                                  used: used, resetsAt: Self.date(w.resetsAt), runsOutAt: Self.date(w.exhaustAt), stale: w.stale ?? false, pace: w.pace))
                }
            }
            let rows: [Row] = get("api/breakdown", [account, .init(name: "by", value: "session"), .init(name: "range", value: "24h"),
                                                    .init(name: "limit", value: "500")]) ?? []
            findFolders(rows.map { $0.name }, configDir: a.configDir)
            for r in rows { out.costByFolder[folders[r.name] ?? "", default: 0] += r.cost }
        }
        return out
    }

    private static func date(_ ms: Double?) -> Date? { ms.map { Date(timeIntervalSince1970: $0 / 1000) } }
    private static func order(_ k: String) -> String { k == "five_hour" ? "0" : k == "seven_day" ? "1" : "2" + k }

    /// claude-usage keeps only the last part of a folder's name, so the full path comes from the
    /// start of the session's transcript. Only the "cwd" value is used.
    private func findFolders(_ ids: [String], configDir: String?) {
        let missing = Set(ids.filter { folders[$0] == nil })
        guard !missing.isEmpty else { return }
        let root = ((configDir ?? "~/.claude") as NSString).expandingTildeInPath + "/projects"
        let fm = FileManager.default
        for dir in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
            for id in missing where folders[id] == nil {
                guard let h = FileHandle(forReadingAtPath: "\(root)/\(dir)/\(id).jsonl") else { continue }
                defer { try? h.close() }
                if let d = try? h.read(upToCount: 262_144), let cwd = Self.folder(in: d) { folders[id] = cwd }
            }
        }
    }

    static func folder(in transcript: Data) -> String? {
        struct Line: Decodable { let cwd: String? }
        for l in transcript.split(separator: 0x0A) {
            if let c = (try? JSONDecoder().decode(Line.self, from: l))?.cwd { return c }
        }
        return nil
    }

    private func get<T: Decodable>(_ path: String, _ query: [URLQueryItem] = []) -> T? {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { c.queryItems = query }
        var data: Data?
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: c.url!) { d, r, _ in
            if (r as? HTTPURLResponse)?.statusCode == 200 { data = d }
            done.signal()
        }.resume()
        done.wait()
        return data.flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}
