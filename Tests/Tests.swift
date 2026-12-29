import Foundation

var failures = 0
func check<T: Equatable>(_ what: String, _ got: T, _ want: T) {
    if got == want { print("ok    \(what)") } else { failures += 1; print("FAIL  \(what): got \(got), want \(want)") }
}

@main enum Tests {
    static func main() throws {
        let home = CommandLine.arguments[1], fm = FileManager.default
        func dir(_ p: String) throws { try fm.createDirectory(atPath: "\(home)/\(p)", withIntermediateDirectories: true) }

        // Projects
        try dir("Projects/group/api/.git"); try dir("stuff/web/.git"); try dir("other/web/.git"); try dir("stuff/web/pkg/sub/.git")
        try dir(".nvm/.git"); try dir("plain/x"); try dir("solo/.git"); try dir("trees/feature")
        try "gitdir: \(home)/stuff/web/.git/worktrees/feature\n".write(toFile: "\(home)/trees/feature/.git", atomically: true, encoding: .utf8)
        let f = ProjectFinder(home: home)
        f.reload(["\(home)/Projects", "\(home)/solo"])
        func root(_ p: String) -> String { f.project(in: "\(home)/\(p)").map { $0.0.path.replacingOccurrences(of: home + "/", with: "") } ?? "-" }
        check("project folder: first level", root("Projects/group/api/src"), "Projects/group")
        check("project folder itself", root("Projects"), "-")
        check("similar prefix is not the folder", root("Projects2/x"), "-")
        check("git repo elsewhere", root("stuff/web/src/a"), "stuff/web")
        check("nested repo uses the outermost", root("stuff/web/pkg/sub/x"), "stuff/web")
        check("same name, different path", root("other/web"), "other/web")
        check("linked worktree goes to its main repo", root("trees/feature/src"), "stuff/web")
        check("chosen folder that is a repo", root("solo/src/deep"), "solo")
        check("tool repo in a hidden folder", root(".nvm/versions"), "-")
        check("folder without git", root("plain/x"), "-")
        check("home", root(""), "-")
        check("outside home", f.project(in: "/usr/lib") == nil, true)
        check("place", f.project(in: "\(home)/Projects/group/api/src/")!.1, "api/src")
        check("claude worktree", f.project(in: "\(home)/Projects/group/.claude/worktrees/otp/x")!.1, "worktree otp")

        // VM owners
        let vm = "com.apple.Virtualization.VirtualMachine"
        func own(_ p: String, _ g: String, _ o: String = "", _ r: [String] = [], _ a: [String] = []) -> String {
            DockerEngines.owner(process: p, args: a, group: g == "macOS" ? .macOS : GroupKey(kind: .app, name: g), ownerProcess: o, running: r) ?? "-"
        }
        check("vm docker", own(vm, "Docker"), "Docker")
        check("vm orbstack", own("OrbStack Helper", "OrbStack"), "OrbStack")
        check("vm colima started from a terminal", own(vm, "iTerm", "limactl", ["Colima"]), "Colima")
        check("vm colima qemu", own("qemu-system-aarch64", "qemu-system-aarch64", "", [], ["-drive", "/Users/a/.colima/_lima/x"]), "Colima")
        check("vm of UTM is not Docker", own(vm, "UTM", "UTM", ["Docker"]), "-")
        check("vm of Claude is not Docker", own(vm, "Claude", "Claude", ["Docker"]), "-")
        check("vm without owner, one engine", own(vm, "macOS", "", ["Docker"]), "Docker")
        check("vm without owner, two engines", own(vm, "macOS", "", ["Docker", "Colima"]), "-")
        check("ordinary process", own("node", "Docker"), "-")

        // Engines: sockets served by mock_docker.py, plus one dead socket file
        let p = DockerPoller(home: home)
        _ = p.readAll()
        let states = p.readAll().filter { $0.engine != "Docker" }.sorted { $0.engine < $1.engine }
        check("running engines", states.map { $0.engine }, ["Colima", "OrbStack"])
        check("container names", states.flatMap { $0.containers.map { $0.name } }, ["col", "orb"])
        check("cores", states.flatMap { $0.containers.map { $0.cores } }, [2.0, 2.0])
        check("memory without cache", states.flatMap { $0.containers.map { $0.mem } }, [200, 200])
        let rates = states.flatMap { $0.containers.map { $0.io } }
        check("container disk rate counts read and write only", rates.allSatisfy { $0 > 0 && $0 <= 2e6 / 0.001 }, true)
        check("dead engine is not reported", states.contains { $0.engine == "Rancher Desktop" }, false)

        // Disk
        try dir("sized")
        try Data(count: 3_000_000).write(to: URL(fileURLWithPath: "\(home)/sized/f"))
        let sized = FolderSize.measure("\(home)/sized")!
        check("folder size", sized.total >= 2_900_000 && sized.total < 3_200_000, true)
        check("a plain file is not shared", sized.own, sized.total)
        check("copy", clonefile("\(home)/sized/f", "\(home)/sized/copy", 0), 0)
        let cloned = FolderSize.measure("\(home)/sized")!
        check("APFS copy counts in the file size", cloned.total >= 5_800_000, true)
        check("APFS copy frees nothing", cloned.own < 200_000, true)
        try dir("links")
        try Data(count: 1_000_000).write(to: URL(fileURLWithPath: "\(home)/links/a"))
        try fm.linkItem(atPath: "\(home)/links/a", toPath: "\(home)/links/b")
        check("hard link counted once", FolderSize.measure("\(home)/links")!.total < 1_200_000, true)
        check("missing folder", FolderSize.measure("\(home)/nope") == nil, true)
        try dir("locked"); chmod("\(home)/locked", 0)
        check("unreadable folder", FolderSize.measure("\(home)/locked") == nil, true)
        chmod("\(home)/locked", 0o755)
        check("disk space", Disk.space().map { $0.free > 0 && $0.free < $0.total } ?? false, true)
        check("disk counters", Disk.counters() != nil, true)     // may be 0 in a virtual machine

        // Clean
        func put(_ p: String, _ bytes: Int = 1_500_000) throws {
            try dir((p as NSString).deletingLastPathComponent)
            try Data(repeating: 7, count: bytes).write(to: URL(fileURLWithPath: "\(home)/\(p)"))
        }
        func git(_ args: String...) throws {
            let t = Process(); t.executableURL = URL(fileURLWithPath: Cleaner.gitPath!)
            t.arguments = ["-C", "\(home)/clean"] + args; t.standardOutput = FileHandle.nullDevice
            try t.run(); t.waitUntilExit()
        }
        for p in ["clean/node_modules/a/big", "clean/node_modules/a/node_modules/b/big", "clean/dist/release.zip", "clean/app/ios/Pods/big", "clean/data/node_modules/big",
                  "clean/lib/node_modules/big", "clean/build/big", "clean/uploads/big", "elsewhere/big"] { try put(p) }
        for p in ["clean/package.json", "clean/app/ios/Podfile", "clean/lib/package.json"] { try put(p, 2) }
        try "node_modules\nPods\ndist\nuploads\n".write(toFile: "\(home)/clean/.gitignore", atomically: true, encoding: .utf8)
        try dir("clean/linked"); try put("clean/linked/package.json", 2)
        try fm.createSymbolicLink(atPath: "\(home)/clean/linked/node_modules", withDestinationPath: "\(home)/elsewhere")
        try git("init", "-q"); try git("add", "-f", "lib/node_modules/big")
        let found = Cleaner.find(in: "\(home)/clean")
        // Left out: no package.json (data), tracked (lib), not ignored (build), unknown name (uploads), a link (linked).
        check("clean finds what can be recreated", Set(found.map { String($0.path.dropFirst(home.count + 7)) }), ["node_modules", "app/ios/Pods", "dist"])
        check("build output is not selected", found.filter { !$0.suggested }.map { ($0.path as NSString).lastPathComponent }, ["dist"])
        var trashed: [String] = []
        try put("clean/app/ios/Podfile", 2); try fm.removeItem(atPath: "\(home)/clean/app/ios/Podfile")
        let left = Cleaner.clean(["node_modules", "app/ios/Pods", "uploads", "linked/node_modules"].map { "\(home)/clean/\($0)" }) { trashed.append($0.lastPathComponent) }
        check("clean checks again before moving", trashed, ["node_modules"])
        check("clean reports what was not moved", left.count, 3)
        check("no Git, nothing to clean", Cleaner.find(in: "\(home)/elsewhere").isEmpty, true)

        // Agents
        check("claude binary", Labels.agent(exe: "/x/claude.app/Contents/MacOS/claude", args: []), "Claude")
        check("Claude desktop app is not an agent", Labels.agent(exe: "/Applications/Claude.app/Contents/MacOS/Claude", args: []), nil)
        check("codex through node", Labels.agent(exe: "/x/node", args: ["node", "/x/node_modules/@openai/codex/bin/codex.js"]), "Codex")
        check("gemini through a link", Labels.agent(exe: "/x/node", args: ["node", "--no-warnings", "/opt/homebrew/bin/gemini"]), "Gemini")
        check("aider through python", Labels.agent(exe: "/x/python3.13", args: ["python", "/x/bin/aider"]), "Aider")
        check("a file about claude is not an agent", Labels.agent(exe: "/usr/bin/vim", args: ["vim", "/x/claude"]), nil)
        check("ordinary script", Labels.agent(exe: "/x/node", args: ["node", "/x/server.js"]), nil)

        // claude-usage, served by mock_claude_usage.py
        let port = try String(contentsOfFile: "\(home)/port", encoding: .utf8)
        let usage = ClaudeUsage(base: URL(string: "http://localhost:\(port)/")!).read()
        check("claude-usage running", usage.running, true)
        check("limits in order, without empty ones", usage.limits.map { $0.label }, ["Session", "Weekly"])
        check("pace", usage.limits.map { $0.pace }, [nil, 41.8])
        check("points from pace", usage.limits.map { $0.lead }, [nil, -12])
        check("limit runs out", usage.limits.first?.runsOutAt, Date(timeIntervalSince1970: 0.5))
        check("claude-usage not running", ClaudeUsage(base: URL(string: "http://localhost:1/")!).read().running, false)

        // Usage from transcripts
        func reply(_ id: String, _ model: String = "claude-opus-5-6", out: Int = 1000, session: String = "s1", folder: String, ago: Double = 60, side: Bool = false) -> String {
            let at = Date().addingTimeInterval(-ago).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            return """
            {"type":"assistant","requestId":"r-\(id)","timestamp":"\(at)","cwd":"\(folder)","sessionId":"\(session)","isSidechain":\(side),"message":{"id":"m-\(id)","model":"\(model)","usage":{"input_tokens":1000,"output_tokens":\(out),"cache_read_input_tokens":100000,"cache_creation_input_tokens":3000,"cache_creation":{"ephemeral_1h_input_tokens":1000},"speed":"standard"}}}

            """
        }
        // 1000 in, 1000 out, 100k read, 2000 written for 5 minutes and 1000 for an hour, at $4 / $20 / $0.20
        let one = (1000 * 4.0 + 1000 * 20 + 100_000 * 0.2 + 2000 * 5 + 1000 * 8) / 1e6
        let web = "\(home)/stuff/web/src", transcript = "\(home)/t/p/s1.jsonl"
        try dir("t/p")
        let start = reply("1", out: 10, folder: web) + reply("1", folder: web) + "{\"type\":\"user\",\"text\":\"\\\"usage\\\" is a word\"}\n"
            + reply("old", folder: web, ago: 40 * 86400) + reply("2", folder: web, ago: 3 * 86400, side: true)
            + "{\"type\":\"custom-title\",\"customTitle\":\"Fix totals\",\"sessionId\":\"s1\"}\n"
        let tail = reply("3", session: "s2", folder: "/tmp/other")
        try (start + String(tail.prefix(200))).write(toFile: transcript, atomically: false, encoding: .utf8)
        let ulog = UsageLog(database: "\(home)/u/usage.sqlite", transcripts: "\(home)/t")!
        func total(_ days: Double) -> Double { ulog.rows(since: Date().addingTimeInterval(-days * 86400)).reduce(0) { $0 + $1.cost } }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
        ulog.scan()
        check("a reply counts once, with its fullest numbers", near(total(1), one), true)
        check("longer period, without replies older than 31 days", near(total(30), 2 * one), true)
        try (start + tail).write(toFile: transcript, atomically: false, encoding: .utf8)
        try (reply("1", session: "fork", folder: web) + reply("4", "claude-new-9", session: "fork", folder: web)).write(toFile: "\(home)/t/p/fork.jsonl", atomically: false, encoding: .utf8)
        ulog.scan()
        check("unfinished line read later, fork not counted twice", near(total(1), 2 * one), true)
        let rep = UsageReport(ulog.rows(since: Date().addingTimeInterval(-86400 * 30)), project: { $0 == web ? "web" : "other" }, title: { ulog.titles()[$0] })
        check("by project", rep.byProject.map { $0.name }, ["web", "other"])
        check("sessions of a project", rep.byProject[0].children.first?.name, "Fix totals")
        check("subagents", near(rep.subagentCost, one), true)
        check("unknown price is marked, not guessed", rep.byModel.filter { $0.unpriced }.map { $0.name }, ["New 9"])
        check("groups add up", [rep.byProject, rep.bySession, rep.byModel].allSatisfy { near($0.reduce(0) { $0 + $1.cost }, rep.cost) }, true)
        check("dated model name", Pricing.name(Pricing.short("claude-haiku-4-5-20251001")), "Haiku 4.5")
        var long = UsageRecord.Tokens(); long.read = 1_000_000
        check("Haiku 5.5 long prompt", near(Pricing.cost("claude-haiku-5-5", long)!, 0.05), true)

        // Limits stored by the Claude desktop app
        try "{\"samples\":[{\"t\":1000000,\"u\":{\"fh\":10,\"sd\":20}},{\"t\":2000000,\"u\":{\"fh\":30,\"sd\":40}}]}".write(toFile: "\(home)/plan.json", atomically: true, encoding: .utf8)
        func limits(_ hours: Double) -> [Double] { UsageStore.desktopLimits("\(home)/plan.json", now: Date(timeIntervalSince1970: 2000 + hours * 3600)).map { $0.used } }
        check("latest limits", limits(1), [30, 40])
        check("5-hour limit too old to show", limits(6), [40])
        let w = Date(timeIntervalSince1970: 2000 + 3600)       // both measured at 2000, one hour ago
        let paced = UsageStore.desktopLimits("\(home)/plan.json", session: w.addingTimeInterval(3 * 3600), weekly: w.addingTimeInterval(84 * 3600), now: w)
        check("time passed", paced.map { $0.pace }, [40, 50])
        check("an older share is compared with the pace at that time", paced.map { $0.lead }, [10, -9])
        check("position in the window", paced.map { $0.position(w) }, ["Now: 2 h 0 min of 5 h", "Now: day 4 of 7"])
        let fresh = UsageStore.desktopLimits("\(home)/plan.json", session: w.addingTimeInterval(4.5 * 3600), now: w)
        check("share from an earlier window is not shown", fresh.map { $0.known }, [false, true])
        check("window without a share has no lead", fresh[0].lead, nil)
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        check("next weekly reset", UsageStore.nextWeekly(8 * 60, now: Date(timeIntervalSince1970: 0), calendar: utc), Date(timeIntervalSince1970: 3 * 86400 + 8 * 3600))
        // Windows: first use 6 h ago, then the first use after its end
        try dir("w/p")
        try ([6.0, 3, 0.5].enumerated().map { reply("w\($0.offset)", folder: web, ago: $0.element * 3600) }.joined()).write(toFile: "\(home)/w/p/a.jsonl", atomically: false, encoding: .utf8)
        let wlog = UsageLog(database: "\(home)/w/u.sqlite", transcripts: "\(home)/w")!
        wlog.scan()
        let began = ((Date().timeIntervalSince1970 - 1800) / 600).rounded(.down) * 600
        check("5-hour window", wlog.sessionEnd().map { abs($0.timeIntervalSince1970 - began - 5 * 3600) <= 600 }, true)
        check("no window after 5 hours without use", wlog.sessionEnd(now: Date().addingTimeInterval(6 * 3600)), nil)
        check("no limit file", UsageStore.desktopLimits("\(home)/nope.json").count, 0)

        // Limits from Claude Code, with a stand-in for the command line tool
        func tool(_ name: String, _ body: String) throws -> String {
            let p = "\(home)/\(name)"
            try "#!/bin/bash\n\(body)\n".write(toFile: p, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: p)
            return p
        }
        func say(_ s: String) -> String { "read -r q; [[ $q == *get_usage* ]] || exit 1; echo 'not json'; echo '{\"type\":\"system\"}'; echo '{\"type\":\"control_response\",\"response\":{\"request_id\":\"limits\",\"response\":\(s)}}'; sleep 20" }
        let ends = "1970-01-08T00:00:00+00:00"
        let answer = ClaudeCode.ask(try tool("claude-ok", say("""
            {"rate_limits_available":true,"rate_limits":{"limits":[{"kind":"session","group":"session","percent":4,"resets_at":"1970-01-01T05:00:00.123456+00:00","scope":null},{"kind":"weekly_all","group":"weekly","percent":42,"resets_at":"\(ends)"},{"kind":"weekly_scoped","group":"weekly","percent":0,"resets_at":"\(ends)","scope":{"model":{"display_name":"Fable"}}},{"kind":"new","group":"other","percent":1}]}}
            """)), folder: home)
        guard case .limits(let live) = answer else { print("FAIL  Claude Code limits: \(answer)"); exit(1) }
        check("Claude Code limits", live.map { "\($0.label) \(Int($0.used))" }, ["5-hour session 4", "Weekly 42", "Weekly (Fable) 0"])
        let zero = Date(timeIntervalSince1970: 3600)
        check("pace of live limits", ClaudeCode.shown(live, at: zero, now: zero)?.map { Int($0.pace ?? -1) }, [20, 0, 0])
        check("old live limits are dropped", ClaudeCode.shown(live, at: zero, now: zero.addingTimeInterval(1900)) == nil, true)
        check("live limits of an ended window are dropped", ClaudeCode.shown(live, at: Date(timeIntervalSince1970: 17900), now: Date(timeIntervalSince1970: 18100)) == nil, true)
        check("signed out", ClaudeCode.ask(try tool("claude-out", say(#"{"rate_limits_available":false,"rate_limits":null}"#)), folder: home), .signedOut)
        check("unknown answer", ClaudeCode.ask(try tool("claude-new", say(#"{"rate_limits_available":"maybe"}"#)), folder: home), .failed)
        check("tool that exits", ClaudeCode.ask(try tool("claude-bad", "exit 1"), folder: home), .failed)
        let asked = Date()
        check("tool that hangs", ClaudeCode.ask(try tool("claude-slow", "sleep 20"), folder: home, timeout: 1), .failed)
        check("a hanging tool is given up", -asked.timeIntervalSinceNow < 3, true)

        // Labels never show secrets
        check("flag value hidden", Labels.label(exe: "/usr/bin/git", comm: "git", args: ["git", "--token=abc"]), "git")
        check("url hidden", Labels.label(exe: "/x/npm", comm: "npm", args: ["npm", "https://u:p@h"]), "npm")
        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
