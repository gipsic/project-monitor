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
        try dir(".claude/projects/a"); try dir(".claude/projects/b")
        try "{\"type\":\"summary\"}\n{\"cwd\":\"\(home)/stuff/web/src\"}\n{\"cwd\":\"/later\"}\n".write(toFile: "\(home)/.claude/projects/a/s1.jsonl", atomically: true, encoding: .utf8)
        try "{\"cwd\":\"/tmp/caf\\u00e9 \\\"x\\\"\"}\n".write(toFile: "\(home)/.claude/projects/b/s2.jsonl", atomically: true, encoding: .utf8)
        let port = try String(contentsOfFile: "\(home)/port", encoding: .utf8)
        let usage = ClaudeUsage(base: URL(string: "http://localhost:\(port)/")!).read()
        check("claude-usage running", usage.running, true)
        check("limits in order, without empty ones", usage.limits.map { $0.label }, ["Session", "Weekly"])
        check("pace", usage.limits.map { $0.pace }, [nil, 41.8])
        check("points from pace", usage.limits.map { $0.lead }, [nil, -12])
        check("limit runs out", usage.limits.first?.runsOutAt, Date(timeIntervalSince1970: 0.5))
        check("cost by first folder of the session", usage.costByFolder, ["\(home)/stuff/web/src": 2, "/tmp/café \"x\"": 3, "": 1])
        check("claude-usage not running", ClaudeUsage(base: URL(string: "http://localhost:1/")!).read().running, false)

        // Labels never show secrets
        check("flag value hidden", Labels.label(exe: "/usr/bin/git", comm: "git", args: ["git", "--token=abc"]), "git")
        check("url hidden", Labels.label(exe: "/x/npm", comm: "npm", args: ["npm", "https://u:p@h"]), "npm")
        print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
