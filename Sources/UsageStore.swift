import Foundation

struct UsageItem: Identifiable, Equatable {
    let id: String
    let name: String
    var cost = 0.0
    var tokens = 0
    var unpriced = false
    var children: [UsageItem] = []
}

struct UsageReport: Equatable {
    var cost = 0.0, tokens = 0, subagentCost = 0.0, unpriced = false
    var byProject: [UsageItem] = [], bySession: [UsageItem] = [], byModel: [UsageItem] = []

    init() {}

    init(_ rows: [UsageRow], project: (String) -> String, title: (String) -> String?) {
        // A session can work in several folders, so its name also covers rows with other folders.
        var last: [String: Double] = [:]
        for r in rows { last[r.session] = max(last[r.session] ?? 0, r.last) }
        let day = Date.FormatStyle(date: .abbreviated, time: .shortened)
        func session(_ id: String) -> String {
            title(id) ?? L("Session เมื่อ \(Date(timeIntervalSince1970: last[id] ?? 0).formatted(day))", "Session on \(Date(timeIntervalSince1970: last[id] ?? 0).formatted(day))")
        }
        for r in rows {
            cost += r.cost; tokens += r.tokens; unpriced = unpriced || r.unpriced
            if r.subagent { subagentCost += r.cost }
        }
        typealias Part = (UsageRow) -> (id: String, name: String)
        func group(_ outer: Part, _ inner: Part) -> [UsageItem] {
            var out: [String: UsageItem] = [:], kids: [String: [String: UsageItem]] = [:]
            func add(_ r: UsageRow, _ i: inout UsageItem) { i.cost += r.cost; i.tokens += r.tokens; i.unpriced = i.unpriced || r.unpriced }
            for r in rows {
                let a = outer(r), b = inner(r)
                add(r, &out[a.id, default: UsageItem(id: a.id, name: a.name)])
                add(r, &kids[a.id, default: [:]][b.id, default: UsageItem(id: a.id + "/" + b.id, name: b.name)])
            }
            func sorted(_ l: some Sequence<UsageItem>) -> [UsageItem] { l.sorted { ($0.cost, $0.tokens, $1.name) > ($1.cost, $1.tokens, $0.name) } }
            return sorted(out.values.map { var i = $0; i.children = sorted((kids[i.id] ?? [:]).values); return i })
        }
        var projects: [String: String] = [:], sessions: [String: String] = [:]
        for r in rows where projects[r.folder] == nil { projects[r.folder] = project(r.folder) }
        for s in last.keys { sessions[s] = session(s) }
        let p: Part = { (projects[$0.folder]!, projects[$0.folder]!) }, s: Part = { ($0.session, sessions[$0.session]!) }
        let m: Part = { ($0.model, Pricing.name($0.model)) }
        byProject = group(p, s); bySession = group(s, m); byModel = group(m, p)
    }
}

/// Claude usage and limits, read from files on this Mac.
final class UsageStore: ObservableObject {
    static let periods = [5, 24, 168, 720]       // hours

    @Published private(set) var report: UsageReport?
    @Published private(set) var limits: [ClaudeLimit] = []
    @Published private(set) var live = false           // `limits` come from Claude Code
    @Published private(set) var signedOut = false      // Claude Code is installed, without a subscription sign-in
    @Published private(set) var progress: Double?      // only during a long first read
    @Published var hours: Int { didSet { UserDefaults.standard.set(hours, forKey: "usageHours"); refresh(scan: false) } }

    /// When the weekly limit resets, in minutes after Sunday 00:00. nil until the user sets it.
    static let weeklyKey = "weeklyReset"
    @Published var weekly: Int? = UserDefaults.standard.object(forKey: weeklyKey) as? Int {
        didSet { UserDefaults.standard.set(weekly, forKey: Self.weeklyKey); refresh(scan: false) }
    }

    private let home: String
    private let queue = DispatchQueue(label: "usage", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let liveQueue = DispatchQueue(label: "claude.code", qos: .utility)
    private var panelOpen = false                              // main thread
    private var askedAt = Date.distantPast                     // liveQueue
    private var answer: (at: Date, limits: [ClaudeCode.Limit])?     // queue
    private var log: UsageLog?
    private lazy var finder = ProjectFinder(home: home)
    private var wanted = 24         // the period, for use on `queue`

    init(home: String = NSHomeDirectory(), database: String? = nil) {
        self.home = home
        let h = UserDefaults.standard.integer(forKey: "usageHours")
        hours = Self.periods.contains(h) ? h : 24
        self.database = database ?? "\(home)/Library/Application Support/Project Monitor/usage.sqlite"
    }
    private let database: String

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 60, leeway: .seconds(5))
        t.setEventHandler { [weak self] in
            self?.update(scan: true)
            DispatchQueue.main.async { if self?.panelOpen == true { self?.askClaude() } }
        }
        t.resume()
        timer = t
        wanted = hours
    }

    func refresh(scan: Bool) {
        let h = hours
        queue.async { [weak self] in self?.wanted = h; self?.update(scan: scan) }
    }

    /// Asking takes a few seconds of CPU time, so it only happens while the panel is open.
    func panel(open: Bool) {
        panelOpen = open
        if open { refresh(scan: true); askClaude() }
    }

    private func askClaude() { liveQueue.async { [weak self] in self?.askNow() } }

    private func askNow() {
        guard askedAt.timeIntervalSinceNow < -55, let path = ClaudeCode.find(home: home) else { return }
        askedAt = Date()
        let a = ClaudeCode.ask(path, folder: (database as NSString).deletingLastPathComponent)
        DispatchQueue.main.async { self.signedOut = a == .signedOut }
        guard case .limits(let l) = a else { return }
        queue.async { self.answer = (Date(), l); self.update(scan: false) }
    }

    /// For the command line snapshot.
    func updateNow() { let h = hours; liveQueue.sync { askNow() }; queue.sync { wanted = h; update(scan: true) } }

    func preview(_ r: UsageReport, _ l: [ClaudeLimit]) { report = r; limits = l }

    private func update(scan: Bool) {
        if log == nil { log = UsageLog(database: database, transcripts: "\(home)/.claude/projects") }
        guard let log else { return }
        if scan {
            let began = Date()
            var shown = Date.distantPast
            log.scan { p in
                guard began.timeIntervalSinceNow < -2, shown.timeIntervalSinceNow < -0.5 else { return }
                shown = Date()
                DispatchQueue.main.async { self.progress = p }
            }
        }
        finder.refresh()
        let desktop = desktopTitles(), titles = log.titles(), h = wanted
        let r = UsageReport(log.rows(since: Date().addingTimeInterval(-Double(h) * 3600)), project: { [finder] f in
            finder.project(in: f)?.0.name ?? (f.isEmpty ? L("ไม่ทราบโปรเจกต์", "Unknown project") : (f as NSString).lastPathComponent)
        }, title: { desktop[$0] ?? titles[$0] })
        let now = answer.flatMap { ClaudeCode.shown($0.limits, at: $0.at) }
        let l = now ?? Self.desktopLimits("\(home)/Library/Application Support/Claude/plan-usage-history.json", session: log.sessionEnd(),
                                   weekly: UserDefaults.standard.object(forKey: Self.weeklyKey).flatMap { $0 as? Int }.flatMap { Self.nextWeekly($0) })
        DispatchQueue.main.async {
            if self.hours == h || self.report == nil { self.report = r }
            self.limits = l
            self.live = now != nil
            self.progress = nil
        }
    }

    /// Session titles from the Claude desktop app.
    private func desktopTitles() -> [String: String] {
        struct Meta: Decodable { let cliSessionId: String?; let title: String? }
        var out: [String: String] = [:]
        let base = URL(fileURLWithPath: "\(home)/Library/Application Support/Claude/claude-code-sessions")
        guard let en = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.contentModificationDateKey]) else { return out }
        for case let u as URL in en where u.lastPathComponent.hasPrefix("local_") && u.pathExtension == "json" {
            guard let m = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, m.timeIntervalSinceNow > -UsageLog.days * 86400,
                  let d = try? Data(contentsOf: u), let x = try? JSONDecoder().decode(Meta.self, from: d),
                  let id = x.cliSessionId, let t = x.title, !t.isEmpty else { continue }
            out[id] = t
        }
        return out
    }

    /// The next weekly reset, from minutes after Sunday 00:00.
    static func nextWeekly(_ minutes: Int, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        calendar.nextDate(after: now, matching: DateComponents(hour: minutes / 60 % 24, minute: minutes % 60, weekday: minutes / 1440 + 1), matchingPolicy: .nextTime)
    }

    /// The Claude desktop app stores the share of each limit from time to time, without reset times. Those
    /// come from `session` and `weekly`, the ends of the windows that are running now.
    static func desktopLimits(_ file: String, session: Date? = nil, weekly: Date? = nil, now: Date = Date()) -> [ClaudeLimit] {
        struct File: Decodable { struct Sample: Decodable { let t: Double; let u: [String: Double] }; let samples: [Sample] }
        let sample = FileManager.default.contents(atPath: file).flatMap { try? JSONDecoder().decode(File.self, from: $0) }?.samples.max { $0.t < $1.t }
        let at = sample.map { Date(timeIntervalSince1970: $0.t / 1000) }
        return [("fh", L("Session 5 ชั่วโมง", "5-hour session"), 5.0, session), ("sd", L("รายสัปดาห์", "Weekly"), 168.0, weekly)].compactMap { key, label, hours, end in
            let span = hours * 3600, start = end?.addingTimeInterval(-span) ?? now.addingTimeInterval(-span)
            func passed(_ d: Date) -> Double? { end == nil ? nil : min(100, max(0, d.timeIntervalSince(start) / span * 100)) }
            // A share from before the window started says nothing about this window.
            let used = at.flatMap { $0 > start ? sample?.u[key] : nil }
            guard used != nil || end != nil else { return nil }
            return ClaudeLimit(id: "desktop/\(key)", label: label, used: used ?? 0, resetsAt: end, runsOutAt: nil, stale: false, pace: passed(now),
                               asOf: used == nil ? nil : at, paceThen: used == nil ? nil : at.flatMap(passed), known: used != nil, estimated: key == "fh")
        }
    }
}
