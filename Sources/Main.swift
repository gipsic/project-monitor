import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        let app = NSApplication.shared
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot") {
            snapshot(png: i + 1 < args.count ? args[i + 1] : nil)
            return
        }
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 { return }
        app.setActivationPolicy(.accessory)
        let d = AppDelegate()
        app.delegate = d
        withExtendedLifetime(d) { app.run() }
    }

    /// Prints one sample, and optionally renders the panel to a PNG. Used for testing.
    static func snapshot(png: String?) {
        let store = Store()
        for _ in 0..<5 { _ = store.sampleNow(); Thread.sleep(forTimeInterval: 3) }
        let s = store.sampleNow()
        print("CPU \(pct(s.cpu))  RAM \(size(s.memUsed)) / \(size(s.memTotal))  swap \(size(s.swapUsed))  disk free \(size(s.diskFree)) of \(size(s.diskTotal)) read \(rate(s.diskRead)) write \(rate(s.diskWrite))  pressure \(s.pressure)  docker: \(s.dockerStatus ?? "ok")")
        let sum = s.groups.reduce(0) { $0 + $1.cpu }
        print("sum of groups \(pct(sum))")
        for g in s.groups.sorted(by: { ($0.key.kind.rawValue, -$0.cpu) < ($1.key.kind.rawValue, -$1.cpu) }) {
            print("[\(g.key.kind)] \(g.key.name)  \(String(format: "%.1f%%", g.cpu * 100))  \(size(g.mem))  \(rate(g.io))  \(g.note ?? "")")
            for a in g.activities.prefix(6) {
                print("      \(String(format: "%5.1f%%", a.cpu * 100))  \(size(a.mem))  \(rate(a.io))  \(a.label) x\(a.count)  \(a.place)")
            }
        }
        print("claude-usage running: \(s.claudeUsageRunning)")
        for l in s.limits { print("limit \(l.label) \(Int(l.used))%") }
        let usage = UsageStore()
        usage.updateNow()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        for l in usage.limits { print("desktop limit \(l.label) \(Int(l.used))%") }
        if let r = usage.report {
            print("usage \(usage.hours) h: \(String(format: "%.2f", r.cost)) USD, \(r.tokens) tokens, unpriced: \(r.unpriced)")
            for u in r.byProject { print("usage \(u.name) \(String(format: "%.2f", u.cost)) in \(u.children.count) sessions") }
        }
        for a in s.agents.sorted(by: { $0.cpu > $1.cpu }) { print("agent \(a.agent) [\(a.project)] \(a.title) \(String(format: "%.1f%%", a.cpu * 100)) \(size(a.mem)) \(rate(a.io)) busiest: \(a.busiest)") }
        guard let png else { return }
        store.snap = s
        let top = s.groups.filter { $0.key.kind == .project }.max { $0.cpu < $1.cpu }
        let view = NSHostingView(rootView: Panel(store: store, space: SpaceStore(), usage: usage, expanded: top.map { [$0.key] } ?? [], scrolls: false)
            .background(Color(nsColor: .windowBackgroundColor)))
        view.frame.size = view.fittingSize
        let win = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        win.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        func save(_ rep: NSBitmapImageRep?, _ path: String) {
            try? rep?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            save(rep, png)
        }
        save(statusImage(s, showTop: true).tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)), png.replacingOccurrences(of: ".png", with: "-bar.png"))
    }
}
