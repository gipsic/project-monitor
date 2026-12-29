import Foundation

struct ClaudeLimit: Identifiable, Equatable {
    let id: String
    let label: String
    let used: Double          // percent
    let resetsAt: Date?
    let runsOutAt: Date?      // set when the current pace reaches the limit before the reset
    let stale: Bool
    var pace: Double? = nil   // percent of the window that has passed
    var asOf: Date? = nil     // when `used` was measured, if that is not now

    var paceThen: Double? = nil   // `pace` at `asOf`
    var known = true          // false: the window is known, but not how much of it is used
    var estimated = false     // the window is worked out from the first reply in it

    /// Points used ahead of (positive) or behind (negative) an even spend over the window.
    /// An older measurement is compared with the pace at that time.
    var lead: Int? { known ? (paceThen ?? pace).map { Int((used - $0).rounded()) } : nil }

    /// "5 min of 5 h" or "day 3 of 7": where the window is now.
    func position(_ now: Date = Date()) -> String? {
        guard let end = resetsAt, let pace, pace < 100, end > now else { return nil }
        let hours = (end.timeIntervalSince(now) / (1 - pace / 100) / 3600).rounded(), passed = hours * 3600 - end.timeIntervalSince(now)
        if hours >= 48 {
            let days = Int((hours / 24).rounded()), day = min(days, max(0, Int(passed / 86400)) + 1)
            return L("ตอนนี้: วันที่ \(day) จาก \(days)", "Now: day \(day) of \(days)")
        }
        let m = max(0, Int(passed / 60)), h = Int(hours)
        return L("ตอนนี้: \(m < 60 ? "\(m) นาที" : "\(m / 60) ชม. \(m % 60) นาที") จาก \(h) ชม.", "Now: \(m < 60 ? "\(m) min" : "\(m / 60) h \(m % 60) min") of \(h) h")
    }
}

/// Reads limits with their reset times from claude-usage (https://github.com/gipsic/claude-usage), when it is running on this Mac.
final class ClaudeUsage {
    struct State { var running = false; var limits: [ClaudeLimit] = [] }

    static var port: Int { let p = UserDefaults.standard.integer(forKey: "claudeUsagePort"); return p > 0 ? p : 4778 }
    static var dashboard: URL { URL(string: "http://localhost:\(port)/")! }

    private let base: URL
    private let queue = DispatchQueue(label: "claude.usage", qos: .utility)
    private let lock = NSLock()
    private var state = State()
    private var busy = false
    private var lastPoll = Date.distantPast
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
        struct Account: Decodable { let id: String; let label: String? }
        struct Window: Decodable {
            let label: String?; let utilization: Double?; let resetsAt: Double?; let exhaustAt: Double?; let stale: Bool?; let pace: Double?
        }
        struct Limits: Decodable { let windows: [String: Window] }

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
        }
        return out
    }

    private static func date(_ ms: Double?) -> Date? { ms.map { Date(timeIntervalSince1970: $0 / 1000) } }
    private static func order(_ k: String) -> String { k == "five_hour" ? "0" : k == "seven_day" ? "1" : "2" + k }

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
