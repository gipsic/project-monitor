import Foundation

/// Asks the Claude Code command line tool on this Mac for the current plan limits. Claude Code uses its own
/// sign-in: this app never sees a token, sends no prompt and uses none of the limit.
/// The request is not documented, so every failure only means "no live numbers".
final class ClaudeCode {
    struct Limit: Equatable { let id: String, label: String, used: Double, end: Date?, span: Double }
    enum Answer: Equatable { case limits([Limit]), signedOut, failed }

    /// Set "claudePath" in the defaults for an unusual place.
    static func find(home: String) -> String? {
        let fm = FileManager.default
        let node = "\(home)/.nvm/versions/node"
        let nvm = ((try? fm.contentsOfDirectory(atPath: node)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(node)/\($0)/bin/claude" }
        let places = [UserDefaults.standard.string(forKey: "claudePath")].compactMap { $0 }
            + ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
               "\(home)/.bun/bin/claude", "\(home)/.volta/bin/claude"] + nvm
        return places.first { fm.isExecutableFile(atPath: $0) }
    }

    static func ask(_ path: String, folder: String, timeout: Double = 30) -> Answer {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let p = Process(), input = Pipe(), output = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        // No settings, hooks, MCP servers or tools, and nothing is saved.
        p.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--no-session-persistence",
                       "--strict-mcp-config", "--setting-sources", "", "--tools", ""]
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("ANTHROPIC") }
        env["PATH"] = (path as NSString).deletingLastPathComponent + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        p.environment = env
        p.standardInput = input; p.standardOutput = output; p.standardError = FileHandle.nullDevice
        signal(SIGPIPE, SIG_IGN)        // the tool may exit before it reads the request
        guard (try? p.run()) != nil else { return .failed }

        let done = DispatchSemaphore(value: 0), lock = NSLock()
        var buffer = Data(), answer: Answer?
        output.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            lock.lock(); defer { lock.unlock() }
            buffer.append(d)
            while answer == nil, let nl = buffer.firstIndex(of: 0x0A) {
                answer = read(buffer[buffer.startIndex..<nl])
                buffer.removeSubrange(buffer.startIndex...nl)
            }
            if answer != nil || d.isEmpty { h.readabilityHandler = nil; done.signal() }
        }
        try? input.fileHandleForWriting.write(contentsOf: Data(#"{"type":"control_request","request_id":"limits","request":{"subtype":"get_usage"}}"#.utf8) + [0x0A])
        _ = done.wait(timeout: .now() + timeout)
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if p.isRunning { p.terminate() }
        lock.lock(); defer { lock.unlock() }
        return answer ?? .failed
    }

    private struct Message: Decodable {
        struct Outer: Decodable { let request_id: String?; let response: Body? }
        struct Body: Decodable { let rate_limits_available: Bool?; let rate_limits: Rates? }
        struct Rates: Decodable { let limits: [Item]?; let five_hour: Window?; let seven_day: Window? }
        struct Window: Decodable { let utilization: Double?; let resets_at: String? }
        struct Item: Decodable {
            struct Scope: Decodable { struct Model: Decodable { let display_name: String? }; let model: Model? }
            let kind: String?; let group: String?; let percent: Double?; let resets_at: String?; let scope: Scope?
        }
        let type: String?; let response: Outer?
    }

    /// nil for a line that is not the answer.
    static func read(_ line: Data) -> Answer? {
        guard let m = try? JSONDecoder().decode(Message.self, from: line) else {
            // The answer, in a form this version does not know
            return line.range(of: Data(#""request_id":"limits""#.utf8)) == nil ? nil : .failed
        }
        guard m.type == "control_response", m.response?.request_id == "limits" else { return nil }
        guard let body = m.response?.response else { return .failed }
        guard body.rate_limits_available == true, let r = body.rate_limits else { return body.rate_limits_available == false ? .signedOut : .failed }
        func date(_ s: String?) -> Date? {
            s.flatMap { ISO8601DateFormatter().date(from: $0.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)) }
        }
        let session = L("Session 5 ชั่วโมง", "5-hour session"), weekly = L("รายสัปดาห์", "Weekly")
        var out: [Limit] = (r.limits ?? []).compactMap { i in
            guard let used = i.percent, let group = i.group, ["session", "weekly"].contains(group) else { return nil }
            let part = i.scope?.model?.display_name
            return Limit(id: "\(i.kind ?? group)/\(part ?? "")", label: group == "session" ? session : part.map { "\(weekly) (\($0))" } ?? weekly,
                         used: used, end: date(i.resets_at), span: (group == "session" ? 5 : 168) * 3600)
        }
        if out.isEmpty {
            for (id, w, label, hours) in [("session/", r.five_hour, session, 5.0), ("weekly_all/", r.seven_day, weekly, 168)] {
                if let u = w?.utilization { out.append(Limit(id: id, label: label, used: u, end: date(w?.resets_at), span: hours * 3600)) }
            }
        }
        return out.isEmpty ? .failed : .limits(out)
    }

    /// nil when the numbers are too old, or a window has ended since.
    static func shown(_ limits: [Limit], at: Date, now: Date = Date()) -> [ClaudeLimit]? {
        guard now.timeIntervalSince(at) < 1800, !limits.contains(where: { $0.end.map { $0 <= now } ?? false }) else { return nil }
        return limits.map { l in
            func passed(_ d: Date) -> Double? { l.end.map { min(100, max(0, 100 - $0.timeIntervalSince(d) / l.span * 100)) } }
            return ClaudeLimit(id: "code/\(l.id)", label: l.label, used: l.used, resetsAt: l.end, runsOutAt: nil, stale: false,
                               pace: passed(now), asOf: at, paceThen: passed(at))
        }
    }
}
