import AppKit
import SwiftUI

/// Draws the panel with made-up data, so that the README shows no real project.
@main enum Demo {
    static func main() {
        _ = NSApplication.shared
        let gb: UInt64 = 1 << 30, mb: UInt64 = 1 << 20
        func group(_ kind: GroupKind, _ name: String, _ acts: [Activity], note: String? = nil) -> UsageGroup {
            var g = UsageGroup(key: GroupKey(kind: kind, name: name, path: kind == .project ? "/demo/\(name)" : ""))
            g.title = name; g.activities = acts; g.note = note
            g.cpu = acts.reduce(0) { $0 + $1.cpu }; g.mem = acts.reduce(0) { $0 + $1.mem }; g.io = acts.reduce(0) { $0 + $1.io }
            return g
        }
        func act(_ l: String, _ p: String, _ c: Double, _ m: UInt64, _ io: Double = 0, n: Int = 1) -> Activity {
            Activity(label: l, place: p, count: n, cpu: c, mem: m, io: io)
        }
        let store = Store()
        var s = Snapshot()
        s.cpu = 0.62; s.memTotal = 16 * gb; s.memUsed = 11 * gb; s.swapUsed = gb
        s.diskTotal = 460 * gb; s.diskFree = 138 * gb; s.diskRead = 24e6; s.diskWrite = 41e6
        s.groups = [
            group(.project, "web-shop", [act("vite", "apps/web", 0.21, 612 * mb, 18e6), act("vitest", "apps/api", 0.09, 340 * mb, 4e6, n: 4),
                                         act("container shop-postgres", "", 0.02, 210 * mb, 9e6), act("Claude: Fix checkout totals", "", 0.01, 190 * mb)]),
            group(.project, "mobile-app", [act("expo", "app", 0.08, 1400 * mb, 2e6), act("Claude: Add dark mode", "worktree dark-mode", 0.01, 180 * mb)]),
            group(.project, "ml-notes", [act("python3.13 -m jupyter", "", 0.004, 520 * mb)]),
            group(.app, "Docker", [act("Docker VM", "", 0.11, 3 * gb, 21e6)], note: "Building for: web-shop"),
            group(.app, "Google Chrome", [act("Google Chrome Helper (Renderer)", "", 0.04, 2600 * mb, 3e5, n: 18)]),
            group(.system, "macOS", [act("WindowServer", "", 0.05, 900 * mb, 8e6)]),
        ]
        s.claudeUsageRunning = true
        let soon = Date().addingTimeInterval(2 * 3600 + 750), week = Date().addingTimeInterval(4 * 86400)
        s.limits = [ClaudeLimit(id: "5h", label: "5-hour session", used: 46, resetsAt: soon, runsOutAt: nil, stale: false, pace: 56),
                    ClaudeLimit(id: "7d", label: "Weekly (all)", used: 78, resetsAt: week, runsOutAt: Date().addingTimeInterval(2 * 86400), stale: false, pace: 43)]
        s.agents = [AgentUsage(id: 1, agent: "Claude", title: "Fix checkout totals", project: "web-shop", cpu: 0.31, mem: 1100 * mb, io: 22e6, busiest: "vitest"),
                    AgentUsage(id: 2, agent: "Codex", title: "", project: "ml-notes", cpu: 0.06, mem: 410 * mb, io: 1e6, busiest: "pytest"),
                    AgentUsage(id: 3, agent: "Claude", title: "Add dark mode", project: "mobile-app", cpu: 0.01, mem: 180 * mb)]
        store.snap = s
        let space = SpaceStore(defaults: nil)
        let places: [StoragePlace] = [.init(name: "Docker Desktop", path: "/demo/docker", hint: "docker system df"),
                                      .init(name: "Xcode DerivedData", path: "/demo/DerivedData"),
                                      .init(name: "npm cache", path: "/demo/npm", hint: "npm cache clean --force"),
                                      .init(name: "Temporary files", path: "/demo/temp")]
        let sizes: [(String, Double, Double)] = [("docker", 48, 48), ("DerivedData", 21, 21), ("npm", 3.4, 3.4), ("temp", 54, 1.2),
                                                 ("web-shop", 2.6, 2.1), ("mobile-app", 4.8, 4.8), ("ml-notes", 7.2, 7.2)]
        space.preview(Dictionary(uniqueKeysWithValues: sizes.map {
            ("/demo/\($0.0)", FolderSize(total: UInt64($0.1 * Double(gb)), own: UInt64($0.2 * Double(gb)), at: Date()))
        }))
        let usage = UsageStore(database: "/dev/null")
        let names = ["1": "Fix checkout totals", "2": "Coupon codes", "3": "Add dark mode", "4": "Clean up notebooks"]
        func used(_ p: String, _ s: String, _ m: String, _ cost: Double, _ side: Bool = false) -> UsageRow {
            UsageRow(folder: p, session: s, model: m, subagent: side, cost: cost, tokens: Int(cost * 2.2e6), unpriced: false, last: 0)
        }
        usage.preview(UsageReport([used("web-shop", "1", "opus-5-6", 9.8), used("web-shop", "1", "sonnet-5-6", 3.1, true), used("web-shop", "2", "opus-5-6", 5.5),
                                   used("mobile-app", "3", "opus-5-6", 9.7), used("ml-notes", "4", "sonnet-5-6", 1.25)], project: { $0 }, title: { names[$0] }), [])
        let cleaner = CleanStore()
        func item(_ p: String, _ mb: Double, _ on: Bool) -> CleanItem {
            CleanItem(path: "/demo/ml-notes/\(p)", size: FolderSize(total: UInt64(mb * 1e6), own: UInt64(mb * 1e6), at: Date()), suggested: on)
        }
        cleaner.preview("/demo/ml-notes", [item("web/node_modules", 3100, true), item("ios/Pods", 1200, true), item("web/dist", 640, false)])
        for (tab, file) in [(0, "panel.png"), (2, "agents.png"), (1, "space.png")] {
            let panel = Panel(store: store, space: space, cleaner: cleaner, usage: usage, usageOpen: ["web-shop"], tab: tab, spacePreview: (["web-shop", "mobile-app", "ml-notes"].map { "/demo/\($0)" }, places),
                              expanded: [s.groups[0].key], scrolls: false)
            render(panel, to: CommandLine.arguments[1] + "/" + file)
        }
    }

    static func render(_ panel: Panel, to file: String) {
        let view = NSHostingView(rootView: panel
            .background(Color(nsColor: .windowBackgroundColor)))
        view.frame.size = view.fittingSize
        let win = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        win.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
        view.cacheDisplay(in: view.bounds, to: rep)
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
    }
}
