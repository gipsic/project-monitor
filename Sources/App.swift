import AppKit
import SwiftUI
import ServiceManagement

// MARK: - Formatting

func pct(_ v: Double) -> String { v > 0 && v < 0.01 ? "<1%" : "\(Int((v * 100).rounded()))%" }
func size(_ b: UInt64) -> String {
    let mb = Double(b) / 1_048_576
    return mb >= 1000 ? String(format: mb >= 102_400 ? "%.0f GB" : "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
}

func rate(_ v: Double) -> String {
    if v < 1024 { return "0" }
    if v < 1_048_576 { return String(format: "%.0f KB/s", v / 1024) }
    return String(format: v < 10_485_760 ? "%.1f MB/s" : "%.0f MB/s", v / 1_048_576)
}

enum SortBy: String { case cpu, ram, disk }

// MARK: - Store

final class Store: ObservableObject {
    @Published var snap = Snapshot()
    var onUpdate: ((Snapshot) -> Void)?
    private let collector = Collector()
    private let queue = DispatchQueue(label: "sampler", qos: .utility)
    private var timer: DispatchSourceTimer?

    func start(every seconds: Double) {
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.5, repeating: seconds, leeway: .milliseconds(300))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            let s = collector.sample()
            DispatchQueue.main.async { self.snap = s; self.onUpdate?(s) }
        }
        t.resume()
        timer = t
    }

    func foldersChanged() { queue.async { [self] in collector.reloadFolders() } }

    func sampleNow() -> Snapshot { queue.sync { collector.sample() } }
}

// MARK: - Popover

struct Meter: View {
    let title: String, value: Double, detail: String, tint: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(pct(value)).font(.title2.weight(.semibold)).monospacedDigit()
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(tint).frame(width: max(4, g.size.width * min(1, value)))
                }
            }.frame(height: 5)
            Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
        }
    }
}

struct GroupRow: View {
    let group: UsageGroup
    @Binding var expanded: Set<GroupKey>
    @ObservedObject var space: SpaceStore
    private var open: Bool { expanded.contains(group.key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if open { expanded.remove(group.key) } else { expanded.insert(group.key) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(.tertiary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(group.title).fontWeight(.medium).lineLimit(1)
                        Text(group.note ?? group.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    numbers(group.cpu, group.mem, group.io, group.key.kind == .project ? space.sizes[group.key.path]?.own : nil).font(.callout)
                }
                .padding(.vertical, 5).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(group.title) CPU \(pct(group.cpu)) RAM \(size(group.mem)) Disk \(rate(group.io))")

            if open {
                ForEach(group.activities.prefix(10)) { a in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(a.count > 1 ? "\(a.label) x\(a.count)" : a.label).lineLimit(1)
                            if !a.place.isEmpty { Text(a.place).foregroundStyle(.tertiary).lineLimit(1) }
                        }
                        Spacer(minLength: 8)
                        numbers(a.cpu, a.mem, a.io, nil)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.leading, 18).padding(.vertical, 2)
                    .help(a.label)
                }
                if group.activities.count > 10 {
                    Text(L("อีก \(group.activities.count - 10) รายการ", "\(group.activities.count - 10) more")).font(.caption).foregroundStyle(.tertiary).padding(.leading, 18)
                }
            }
        }
    }

    private func numbers(_ cpu: Double, _ mem: UInt64, _ io: Double, _ folder: UInt64?) -> some View {
        HStack(spacing: 0) {
            Text(pct(cpu)).frame(width: 44, alignment: .trailing)
            Text(size(mem)).frame(width: 66, alignment: .trailing)
            Text(rate(io)).frame(width: 74, alignment: .trailing)
            Text(folder.map(size) ?? "").frame(width: 66, alignment: .trailing)
        }.monospacedDigit()
    }
}

struct Panel: View {
    @ObservedObject var store: Store
    @AppStorage("sortBy") private var sortBy = SortBy.cpu
    @ObservedObject var space: SpaceStore
    @ObservedObject var cleaner: CleanStore
    let usage: UsageStore
    var usageOpen: Set<String> = []
    @State var tab = 0
    var spacePreview: (projects: [String], places: [StoragePlace])?
    @AppStorage("showTop") private var showTop = true
    @State var expanded: Set<GroupKey> = []
    @State private var allApps = false
    @AppStorage("lang") private var lang = "auto"
    @State private var folders = ProjectFinder.folders()
    @State private var atLogin = SMAppService.mainApp.status == .enabled
    var scrolls = true

    // Written out because older Swift versions make the generated one private.
    init(store: Store, space: SpaceStore, cleaner: CleanStore = CleanStore(), usage: UsageStore = UsageStore(), usageOpen: Set<String> = [], tab: Int = 0, spacePreview: (projects: [String], places: [StoragePlace])? = nil,
         expanded: Set<GroupKey> = [], scrolls: Bool = true) {
        self.store = store
        self.space = space
        self.cleaner = cleaner
        self.usage = usage
        self.usageOpen = usageOpen
        self.spacePreview = spacePreview
        self.scrolls = scrolls
        _tab = State(initialValue: tab)
        _expanded = State(initialValue: expanded)
    }

    private func save(_ list: [String]) {
        folders = list
        UserDefaults.standard.set(list, forKey: ProjectFinder.defaultsKey)
        store.foldersChanged()
    }

    private func addFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.message = L("เลือก folder ที่เก็บโปรเจกต์ แต่ละ folder ย่อยนับเป็น 1 โปรเจกต์",
                      "Choose a folder that holds projects. Each subfolder counts as one project.")
        NSApp.activate()
        guard p.runModal() == .OK, let path = p.url?.path, !folders.contains(path) else { return }
        save(folders + [path])
    }

    private func sorted(_ g: [UsageGroup]) -> [UsageGroup] {
        g.sorted {
            if sortBy == .disk, abs($0.io - $1.io) > 10_240 { return $0.io > $1.io }
            if sortBy == .cpu, abs($0.cpu - $1.cpu) > 0.003 { return $0.cpu > $1.cpu }
            return $0.mem > $1.mem
        }
    }

    var body: some View {
        let s = store.snap
        let diskUsed = s.diskTotal > 0 ? 1 - Double(s.diskFree) / Double(s.diskTotal) : 0
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 18) {
                Meter(title: "CPU", value: s.cpu, detail: "\(ProcessInfo.processInfo.activeProcessorCount) cores",
                      tint: s.cpu > 0.85 ? .red : .accentColor)
                Meter(title: "RAM", value: Double(s.memUsed) / Double(s.memTotal),
                      detail: "\(size(s.memUsed)), swap \(size(s.swapUsed))",
                      tint: s.pressure >= 4 ? .red : s.pressure >= 2 ? .orange : .accentColor)
                Meter(title: "Disk", value: diskUsed, detail: L("ว่าง \(size(s.diskFree))", "\(size(s.diskFree)) free"),
                      tint: diskUsed > 0.95 ? .red : diskUsed > 0.9 ? .orange : .accentColor)
            }
            Text(L("Disk I/O: read \(rate(s.diskRead)), write \(rate(s.diskWrite))", "Disk I/O: read \(rate(s.diskRead)), write \(rate(s.diskWrite))"))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Picker("", selection: $tab) {
                Text(L("กำลังใช้งาน", "Activity")).tag(0)
                Text("AI agent").tag(2)
                Text(L("พื้นที่ disk", "Disk space")).tag(1)
            }.pickerStyle(.segmented).labelsHidden()
            if tab == 0 { Picker("", selection: $sortBy) {
                Text(L("เรียงตาม CPU", "Sort by CPU")).tag(SortBy.cpu)
                Text(L("เรียงตาม RAM", "Sort by RAM")).tag(SortBy.ram)
                Text(L("เรียงตาม Disk", "Sort by Disk")).tag(SortBy.disk)
            }.pickerStyle(.segmented).labelsHidden().controlSize(.small) }

            if scrolls { ScrollView { content(s) }.frame(height: 400) } else { content(s) }

            if let d = s.dockerStatus {
                Label(d, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Menu(L("ตั้งค่า", "Settings")) {
                    Menu(L("Folder โปรเจกต์", "Project folders")) {
                        ForEach(folders, id: \.self) { f in
                            Menu((f as NSString).abbreviatingWithTildeInPath) {
                                Button(L("ลบออกจากรายการ", "Remove from list")) { save(folders.filter { $0 != f }) }
                            }
                        }
                        Divider()
                        Button(L("เพิ่ม folder...", "Add folder...")) { addFolder() }
                    }
                    Picker(L("ภาษา", "Language"), selection: $lang) {
                        Text(L("ตามระบบ", "System")).tag("auto")
                        Text("ไทย").tag("th")
                        Text("English").tag("en")
                    }
                    Divider()
                    Toggle(L("แสดงชื่อที่ใช้ CPU สูงสุดบน menu bar", "Show top CPU user in menu bar"), isOn: $showTop)
                    Toggle(L("เปิดอัตโนมัติเมื่อ login", "Open at login"), isOn: $atLogin)
                }.fixedSize()
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }.controlSize(.small)
        }
        .padding(14).frame(width: 510)
        .onChange(of: atLogin) { _, on in
            do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
            catch { atLogin = SMAppService.mainApp.status == .enabled }
        }
    }

    @ViewBuilder private func content(_ s: Snapshot) -> some View {
        if tab == 0 { list(s) } else if tab == 2 { AgentView(snap: s, usage: usage, open: usageOpen).padding(.trailing, scrolls ? 10 : 0) } else {
            SpaceView(space: space, cleaner: cleaner, running: s.groups.filter { $0.key.kind == .project }.map { $0.key.path }, preview: spacePreview)
                .padding(.trailing, scrolls ? 10 : 0)
        }
    }

    @ViewBuilder private func list(_ s: Snapshot) -> some View {
        let projects = sorted(s.groups.filter { $0.key.kind == .project })
        let others = sorted(s.groups.filter { $0.key.kind != .project })
        VStack(alignment: .leading, spacing: 0) {
            header(L("โปรเจกต์", "Projects"))
            if projects.isEmpty {
                Text(L("ไม่มี process จากโปรเจกต์ที่รันอยู่ เพิ่ม folder ได้ในเมนูตั้งค่า", "No project processes are running. Add folders in Settings.")).font(.caption).foregroundStyle(.secondary).padding(.vertical, 6)
            }
            ForEach(projects) { GroupRow(group: $0, expanded: $expanded, space: space) }
            header(L("App และระบบ", "Apps and system")).padding(.top, 10)
            ForEach(others.prefix(allApps ? others.count : 8)) { GroupRow(group: $0, expanded: $expanded, space: space) }
            if others.count > 8 {
                Button(allApps ? L("แสดงน้อยลง", "Show less") : L("แสดงทั้งหมด \(others.count) รายการ", "Show all \(others.count)")) { allApps.toggle() }
                    .buttonStyle(.link).font(.caption).padding(.top, 4)
            }
        }.padding(.trailing, scrolls ? 10 : 0)
    }

    private func header(_ t: String) -> some View {
        HStack(spacing: 0) {
            Text(t)
            Spacer()
            Text("CPU").frame(width: 44, alignment: .trailing)
            Text("RAM").frame(width: 66, alignment: .trailing)
            Text("Disk I/O").frame(width: 74, alignment: .trailing)
            Text(L("ขนาด", "Size")).frame(width: 66, alignment: .trailing)
        }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 2)
    }
}

// MARK: - Menu bar

func statusImage(_ s: Snapshot, showTop: Bool) -> NSImage {
    let ram = Double(s.memUsed) / Double(s.memTotal)
    let top = s.groups.filter { $0.key.kind != .system }.max { $0.cpu < $1.cpu }
    let line1 = "CPU \(pct(s.cpu))  RAM \(pct(ram))"
    let two = showTop && (top?.cpu ?? 0) >= 0.01
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    func text(_ t: String, _ pt: CGFloat, _ w: NSFont.Weight) -> NSAttributedString {
        NSAttributedString(string: t, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: pt, weight: w),
                                                   .foregroundColor: NSColor.black, .paragraphStyle: style])
    }
    let a = text(line1, showTop ? 9.5 : 12, .semibold)
    let width: CGFloat = showTop ? 98 : 136     // fixed, so neighbouring icons do not move
    let img = NSImage(size: NSSize(width: width, height: 22), flipped: false) { _ in
        if two, let top {
            a.draw(in: NSRect(x: 0, y: 10, width: width, height: 12))
            text("\(top.title) \(pct(top.cpu))", 9, .regular).draw(in: NSRect(x: 0, y: -1, width: width, height: 12))
        } else {
            let h = a.size().height
            a.draw(in: NSRect(x: 0, y: (22 - h) / 2, width: width, height: h))
        }
        return true
    }
    img.isTemplate = true
    img.accessibilityDescription = line1
    return img
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let store = Store()
    private let space = SpaceStore()
    private let usage = UsageStore()
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private var observer: NSObjectProtocol?

    func applicationDidFinishLaunching(_ n: Notification) {
        UserDefaults.standard.register(defaults: ["showTop": true])
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "ProjectMonitor"
        item.button?.target = self
        item.button?.action = #selector(toggle)
        popover.behavior = .transient
        popover.delegate = self
        // Without this the popover opens at a stale size and then grows past the top of the screen.
        let host = NSHostingController(rootView: Panel(store: store, space: space, usage: usage))
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        store.onUpdate = { [weak self] _ in self?.redraw() }
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.redraw() }
        redraw()
        store.start(every: 5)
        usage.start()
        if CommandLine.arguments.contains("--open-panel") {     // for testing the panel position
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.toggle() }
        }
    }

    private func redraw() {
        item.button?.image = statusImage(store.snap, showTop: UserDefaults.standard.bool(forKey: "showTop"))
    }

    @objc private func toggle() {
        guard let b = item.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        store.start(every: 2)
        usage.panel(open: true)
        space.measureStale(store.snap.groups.filter { $0.key.kind == .project }.map { $0.key.path })
        if let v = popover.contentViewController?.view {
            v.layoutSubtreeIfNeeded()
            popover.contentSize = v.fittingSize
        }
        NSApp.activate()
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
    }

    func popoverDidClose(_ n: Notification) { store.start(every: 5); usage.panel(open: false) }
}
