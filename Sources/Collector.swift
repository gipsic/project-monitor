import Foundation
import Darwin

// MARK: - Model

enum GroupKind: Int { case project, app, system }

struct GroupKey: Hashable {
    let kind: GroupKind
    let name: String
    var path = ""        // tells apart projects that have the same name
    static let macOS = GroupKey(kind: .system, name: "macOS")
    static let claudeScratch = GroupKey(kind: .project, name: "Claude (No folder)")
}

struct Activity: Identifiable {
    var label: String
    var place: String
    var count: Int
    var cpu: Double      // fraction of the whole machine, 0...1
    var mem: UInt64
    var io: Double = 0   // bytes read and written per second
    var isShell = false
    var id: String { label + "|" + place }
}

struct UsageGroup: Identifiable {
    let key: GroupKey
    var cpu: Double = 0
    var mem: UInt64 = 0
    var io: Double = 0
    var activities: [Activity] = []
    var note: String?
    var title = ""
    var id: GroupKey { key }

    var summary: String {
        let named = activities.filter { !$0.isShell }
        let list = (named.isEmpty ? activities : named).prefix(3).map { $0.label }
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }.joined(separator: ", ")
    }
}

/// One running AI agent, with everything it started.
struct AgentUsage: Identifiable {
    let id: Int32            // pid
    let agent: String
    var title = ""
    var project = ""
    var cpu: Double = 0
    var mem: UInt64 = 0
    var io: Double = 0
    var busiest = ""         // the child process that uses the most CPU
    var busiestCPU: Double = 0
}

struct ProjectCost: Identifiable {
    let project: String
    let cost: Double         // US dollars at API prices
    var id: String { project }
}

struct Snapshot {
    var agents: [AgentUsage] = []
    var claudeUsageRunning = false
    var limits: [ClaudeLimit] = []
    var usage: [ProjectCost] = []
    var cpu: Double = 0
    var memUsed: UInt64 = 0
    var memTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    var swapUsed: UInt64 = 0
    var pressure: Int = 1            // 1 normal, 2 warning, 4 critical
    var diskFree: UInt64 = 0
    var diskTotal: UInt64 = 0
    var diskRead: Double = 0         // bytes per second, all physical disks
    var diskWrite: Double = 0
    var groups: [UsageGroup] = []
    var dockerStatus: String?
}

// MARK: - Per-process reads

private struct Proc {
    var pid: pid_t
    var ppid: pid_t
    var comm: String
    var exe: String = ""
    var start: UInt64 = 0
    var cpuNs: UInt64 = 0
    var mem: UInt64 = 0
    var io: UInt64 = 0
    var cwd: String = ""
    var args: [String] = []
}

private struct ProcID: Hashable { let pid: pid_t; let start: UInt64 }

private let timebase: Double = {
    var tb = mach_timebase_info_data_t()
    mach_timebase_info(&tb)
    return Double(tb.numer) / Double(tb.denom)
}()

private func cString<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in
        String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }
}

private func readArgs(_ pid: pid_t) -> [String] {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
    var buf = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [] }
    let argc = buf.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
    var i = 4
    while i < size, buf[i] != 0 { i += 1 }       // executable path
    while i < size, buf[i] == 0 { i += 1 }       // padding
    var out: [String] = []
    // Stop at argc: the environment follows and must never be read.
    while i < size, out.count < min(Int(argc), 16) {
        let s = i
        while i < size, buf[i] != 0 { i += 1 }
        out.append(String(decoding: buf[s..<i], as: UTF8.self))
        i += 1
    }
    return out
}

private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
/// Maps helpers started by launchd (WebKit, Virtualization) to the app that owns them.
private let responsiblePid: ResponsibleFn? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2),
                          "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(sym, to: ResponsibleFn.self)
}()

// MARK: - Collector

final class Collector {
    private let home = NSHomeDirectory()
    private let finder = ProjectFinder()
    private let ncpu = Double(ProcessInfo.processInfo.activeProcessorCount)

    private var lastCpu: [ProcID: UInt64] = [:]
    private var lastIO: [ProcID: UInt64] = [:]
    private var lastDisk: (read: UInt64, write: UInt64)?
    private var space: (free: UInt64, total: UInt64)?
    private var spaceReadAt = Date.distantPast
    private var lastTicks: (busy: Double, total: Double)?
    private var lastTime: UInt64 = 0
    private var argCache: [ProcID: (exe: String, args: [String])] = [:]
    private var titles: [String: String] = [:]
    private var titlesReadAt = Date.distantPast
    let docker = DockerPoller()
    let claude = ClaudeUsage()

    func reloadFolders() { finder.reload(ProjectFinder.folders()) }

    func sample() -> Snapshot {
        docker.poll()
        claude.poll()
        refreshTitles()
        finder.refresh()

        var snap = Snapshot()
        readMemory(&snap)
        snap.cpu = readTotalCPU()

        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let wall = lastTime == 0 ? 0 : Double(now - lastTime)
        let prevTime = lastTime
        lastTime = now

        if Date().timeIntervalSince(spaceReadAt) > 30 { space = Disk.space(); spaceReadAt = Date() }
        snap.diskFree = space?.free ?? 0
        snap.diskTotal = space?.total ?? 0
        let disk = Disk.counters()
        if let d = disk, let l = lastDisk, wall > 0 {
            snap.diskRead = d.read >= l.read ? Double(d.read - l.read) / wall * 1e9 : 0
            snap.diskWrite = d.write >= l.write ? Double(d.write - l.write) / wall * 1e9 : 0
        }
        lastDisk = disk

        let procs = readProcs()
        var newIO: [ProcID: UInt64] = [:]
        var ioRate: [pid_t: Double] = [:]
        var newCpu: [ProcID: UInt64] = [:]
        var newArgs: [ProcID: (exe: String, args: [String])] = [:]
        var cpuShare: [pid_t: Double] = [:]
        for p in procs.values {
            let id = ProcID(pid: p.pid, start: p.start)
            newCpu[id] = p.cpuNs
            newIO[id] = p.io
            if let a = argCache[id] { newArgs[id] = a }
            guard wall > 0 else { continue }
            let startedNs = UInt64(Double(p.start) * timebase)
            let isNew = p.start > 0 && startedNs >= prevTime
            let ioDelta = lastIO[id].map { p.io >= $0 ? p.io - $0 : 0 } ?? (isNew ? p.io : 0)
            ioRate[p.pid] = Double(ioDelta) / wall * 1e9
            let delta: UInt64
            if let old = lastCpu[id] {
                delta = p.cpuNs >= old ? p.cpuNs - old : 0
            } else {
                delta = isNew ? p.cpuNs : 0
            }
            cpuShare[p.pid] = min(1, Double(delta) / wall / ncpu)
        }
        lastCpu = newCpu
        lastIO = newIO
        argCache = newArgs

        (snap.groups, snap.agents) = group(procs, cpuShare, ioRate, totalCPU: snap.cpu, totalIO: snap.diskRead + snap.diskWrite)
        let usage = claude.current()
        snap.claudeUsageRunning = usage.running
        snap.limits = usage.limits
        snap.usage = costs(usage.costByFolder)
        snap.dockerStatus = docker.current().compactMap { $0.error }.first
        return snap
    }

    // MARK: Reading

    private func readProcs() -> [pid_t: Proc] {
        var pids = [pid_t](repeating: 0, count: 8192)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var out: [pid_t: Proc] = [:]
        var denied: [pid_t] = []
        for pid in pids.prefix(Int(max(0, n))) where pid > 0 {
            var info = proc_bsdshortinfo()
            let isz = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, isz) == isz else { continue }
            var p = Proc(pid: pid, ppid: pid_t(info.pbsi_ppid), comm: cString(info.pbsi_comm))

            var path = [CChar](repeating: 0, count: 4096)
            if proc_pidpath(pid, &path, 4096) > 0 { p.exe = String(cString: path) }

            var ru = rusage_info_v4()
            let rc = withUnsafeMutablePointer(to: &ru) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            if rc == 0 {
                p.start = ru.ri_proc_start_abstime
                p.cpuNs = UInt64(Double(ru.ri_user_time + ru.ri_system_time) * timebase)
                p.mem = ru.ri_phys_footprint
                p.io = ru.ri_diskio_bytesread + ru.ri_diskio_byteswritten
                var v = proc_vnodepathinfo()
                let vsz = Int32(MemoryLayout<proc_vnodepathinfo>.size)
                if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, vsz) == vsz {
                    p.cwd = cString(v.pvi_cdir.vip_path)
                }
                let id = ProcID(pid: pid, start: p.start)
                if let c = argCache[id], c.exe == p.exe {
                    p.args = c.args
                } else {
                    p.args = readArgs(pid)
                    argCache[id] = (p.exe, p.args)
                }
            } else {
                denied.append(pid)
            }
            out[pid] = p
        }
        if !denied.isEmpty { readDenied(denied, &out) }
        return out
    }

    /// Processes of other users (root, _windowserver) are only readable through the setuid `ps`.
    private func readDenied(_ pids: [pid_t], _ out: inout [pid_t: Proc]) {
        let t = Process()
        t.executableURL = URL(fileURLWithPath: "/bin/ps")
        t.arguments = ["-o", "pid=,rss=,time=", "-p", pids.map(String.init).joined(separator: ",")]
        let pipe = Pipe()
        t.standardOutput = pipe
        t.standardError = FileHandle.nullDevice
        guard (try? t.run()) != nil else { return }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        t.waitUntilExit()
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: " ")
            guard f.count == 3, let pid = pid_t(f[0]), let rss = UInt64(f[1]) else { continue }
            let secs = f[2].split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
            out[pid]?.mem = rss * 1024
            out[pid]?.cpuNs = UInt64(secs * 1e9)
        }
    }

    private func readTotalCPU() -> Double {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard rc == KERN_SUCCESS else { return 0 }
        let t = info.cpu_ticks   // user, system, idle, nice
        let busy = Double(t.0) + Double(t.1) + Double(t.3)
        let total = busy + Double(t.2)
        defer { lastTicks = (busy, total) }
        guard let l = lastTicks, total > l.total else { return 0 }
        return min(1, max(0, (busy - l.busy) / (total - l.total)))
    }

    private func readMemory(_ s: inout Snapshot) {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let rc = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        if rc == KERN_SUCCESS {
            // Same formula as "Memory Used" in Activity Monitor.
            let app = UInt64(vm.internal_page_count) - min(UInt64(vm.purgeable_count), UInt64(vm.internal_page_count))
            let pages = app + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)
            s.memUsed = min(pages * UInt64(getpagesize()), s.memTotal)
        }
        var sw = xsw_usage()
        var sz = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &sw, &sz, nil, 0) == 0 { s.swapUsed = sw.xsu_used }
        var level: Int32 = 1
        sz = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &sz, nil, 0) == 0 { s.pressure = Int(level) }
    }

    /// Title of the most recently active Claude session per folder.
    private func refreshTitles() {
        guard Date().timeIntervalSince(titlesReadAt) > 30 else { return }
        titlesReadAt = Date()
        let base = URL(fileURLWithPath: "\(home)/Library/Application Support/Claude/claude-code-sessions")
        guard let en = FileManager.default.enumerator(at: base, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        struct Meta: Decodable { let cwd: String?; let title: String?; let lastActivityAt: Double?; let isArchived: Bool? }
        var best: [String: (Double, String)] = [:]
        for case let url as URL in en where url.lastPathComponent.hasPrefix("local_") && url.pathExtension == "json" {
            guard let m = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  m.timeIntervalSinceNow > -3 * 86400,
                  let d = try? Data(contentsOf: url),
                  let meta = try? JSONDecoder().decode(Meta.self, from: d),
                  let cwd = meta.cwd, let title = meta.title, !title.isEmpty, meta.isArchived != true
            else { continue }
            let at = meta.lastActivityAt ?? 0
            if at > (best[cwd]?.0 ?? -1) { best[cwd] = (at, title) }
        }
        titles = best.mapValues { $0.1 }
    }

    // MARK: Attribution

    func costs(_ byFolder: [String: Double]) -> [ProjectCost] {
        var out: [String: Double] = [:]
        for (folder, cost) in byFolder where cost > 0 {
            let name = finder.project(in: folder)?.0.name ?? (folder.isEmpty ? L("ไม่ทราบโปรเจกต์", "Unknown project") : (folder as NSString).lastPathComponent)
            out[name, default: 0] += cost
        }
        return out.map { ProjectCost(project: $0.key, cost: $0.value) }.sorted { $0.cost > $1.cost }
    }

    private func appName(_ exe: String) -> String? {
        if exe.contains("/CoreSimulator/") { return "iOS Simulator" }
        if exe.hasPrefix("/System/Library/") || exe.hasPrefix("/usr/libexec/") { return nil }
        guard let r = exe.range(of: ".app/") else { return nil }
        let name = (String(exe[..<r.lowerBound]) as NSString).lastPathComponent
        if name == "Python" { return nil }
        return name == "claude" ? "Claude" : name
    }

    private func isSystem(_ exe: String) -> Bool {
        exe.isEmpty || ["/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/sbin/", "/bin/", "/Library/Apple/"].contains { exe.hasPrefix($0) }
    }

    /// The container engine whose virtual machine this process is, or nil.
    private func engine(_ p: Proc, _ key: GroupKey, _ procs: [pid_t: Proc], _ running: [DockerPoller.State]) -> String? {
        let name = (p.exe as NSString).lastPathComponent
        let ownerExe = responsiblePid.flatMap { procs[$0(p.pid)]?.exe } ?? ""
        return DockerEngines.owner(process: name, args: p.args, group: key,
                                   ownerProcess: (ownerExe as NSString).lastPathComponent,
                                   running: running.map { $0.engine })
    }

    private func group(_ procs: [pid_t: Proc], _ share: [pid_t: Double], _ ioRate: [pid_t: Double],
                       totalCPU: Double, totalIO: Double) -> ([UsageGroup], [AgentUsage]) {
        var memo: [pid_t: (GroupKey, String)] = [:]

        func resolve(_ pid: pid_t, _ depth: Int = 0) -> (GroupKey, String) {
            if let m = memo[pid] { return m }
            guard let p = procs[pid], depth < 40 else { return (.macOS, "") }
            let result: (GroupKey, String) = {
                if let r = finder.project(in: p.cwd + "/") { return r }
                if let r = finder.project(in: p.exe) { return (r.0, "") }
                let app = appName(p.exe)
                if app == nil, !isSystem(p.exe) {
                    for a in p.args.prefix(8) { if let r = finder.project(in: a) { return (r.0, "") } }
                }
                let parent = p.ppid > 1 ? resolve(p.ppid, depth + 1) : nil
                if let parent, parent.0.kind == .project { return (parent.0, parent.1) }
                if let app { return (GroupKey(kind: .app, name: app), "") }
                if let parent { return (parent.0, "") }
                if isSystem(p.exe) {
                    if let r = responsiblePid?(pid), r > 1, r != pid, let owner = procs[r], let a = appName(owner.exe) {
                        return (GroupKey(kind: .app, name: a), "")
                    }
                    return (.macOS, "")
                }
                return (GroupKey(kind: .app, name: (p.exe as NSString).lastPathComponent), "")
            }()
            memo[pid] = result
            return result
        }

        var roots: [pid_t: pid_t] = [:]          // 0: not started by an agent
        func agentRoot(_ pid: pid_t, _ depth: Int = 0) -> pid_t {
            if let r = roots[pid] { return r }
            guard let p = procs[pid], depth < 40 else { return 0 }
            let above = p.ppid > 1 ? agentRoot(p.ppid, depth + 1) : 0
            var r = above
            if let kind = Labels.agent(exe: p.exe, args: p.args) {
                // A launcher and its worker, or a subagent, belong to the agent that started them.
                let same = procs[above].flatMap { Labels.agent(exe: $0.exe, args: $0.args) } == kind
                r = same ? above : pid
            }
            roots[pid] = r
            return r
        }
        var agents: [pid_t: AgentUsage] = [:]

        var claudePerCwd: [String: Int] = [:]
        for p in procs.values where Labels.isClaude(p.exe) { claudePerCwd[p.cwd, default: 0] += 1 }

        var groups: [GroupKey: UsageGroup] = [:]
        var acts: [GroupKey: [String: Activity]] = [:]
        func add(_ key: GroupKey, _ a: Activity) {
            groups[key, default: UsageGroup(key: key)].cpu += a.cpu
            groups[key]!.mem += a.mem
            groups[key]!.io += a.io
            if var e = acts[key]?[a.id] {
                e.cpu += a.cpu; e.mem += a.mem; e.io += a.io; e.count += a.count
                acts[key]![a.id] = e
            } else {
                acts[key, default: [:]][a.id] = a
            }
        }

        var measured = 0.0, measuredIO = 0.0
        let engines = docker.current()
        var vms: [String: (cpu: Double, mem: UInt64, io: Double)] = [:]
        var builders = Set<String>()
        for p in procs.values {
            let cpu = share[p.pid] ?? 0
            let io = ioRate[p.pid] ?? 0
            measured += cpu
            measuredIO += io
            let (key, place) = resolve(p.pid)
            let root = agentRoot(p.pid)
            if root != 0, let r = procs[root], let kind = Labels.agent(exe: r.exe, args: r.args) {
                var a = agents[root] ?? AgentUsage(id: root, agent: kind, title: kind == "Claude" && claudePerCwd[r.cwd] == 1 ? titles[r.cwd] ?? "" : "",
                                                   project: resolve(root).0.name)
                a.cpu += cpu; a.mem += p.mem; a.io += io
                if p.pid != root, cpu > 0.005, cpu > a.busiestCPU, !Labels.isMinor(p.exe) {
                    a.busiest = Labels.label(exe: p.exe, comm: p.comm, args: p.args); a.busiestCPU = cpu
                }
                agents[root] = a
            }
            if let e = engine(p, key, procs, engines) {
                let old = vms[e] ?? (0, 0, 0)
                vms[e] = (old.cpu + cpu, old.mem + p.mem, old.io + io)
                continue
            }
            var label = Labels.label(exe: p.exe, comm: p.comm, args: p.args)
            if Labels.isClaude(p.exe), claudePerCwd[p.cwd] == 1, let t = titles[p.cwd] { label = "Claude: \(t)" }
            if label.hasPrefix("docker"), label.hasSuffix(" build"), key.kind == .project { builders.insert(key.name) }
            add(key, Activity(label: label, place: place, count: 1, cpu: cpu, mem: p.mem, io: io, isShell: Labels.isMinor(p.exe)))
        }

        for (name, vm) in vms {
            splitVM(name, cpu: vm.cpu, mem: vm.mem, io: vm.io, containers: engines.first { $0.engine == name }?.containers ?? [], add: add)
        }
        if !builders.isEmpty, let busiest = vms.max(by: { $0.value.cpu < $1.value.cpu })?.key {
            groups[GroupKey(kind: .app, name: busiest)]?.note = L("กำลัง build ให้: ", "Building for: ") + builders.sorted().joined(separator: ", ")
        }

        let rest = totalCPU - measured
        let restIO = max(0, totalIO - measuredIO)
        if rest > 0.001 || restIO > 1000 {
            add(.macOS, Activity(label: L("kernel, swap และ process ที่วัดแยกไม่ได้", "kernel, swap and processes that cannot be measured"), place: "", count: 1, cpu: max(0, rest), mem: 0, io: restIO))
        }

        let sameName = Dictionary(grouping: groups.keys, by: { $0.name.lowercased() })
        let result: [UsageGroup] = groups.values.map { g in
            var g = g
            let parent = ((g.key.path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            g.title = (sameName[g.key.name.lowercased()]?.count ?? 1) > 1 && !parent.isEmpty ? "\(parent)/\(g.key.name)" : g.key.name
            g.activities = (acts[g.key].map { Array($0.values) } ?? []).sorted {
                abs($0.cpu - $1.cpu) > 0.002 ? $0.cpu > $1.cpu : $0.mem > $1.mem
            }
            return g
        }
        return (result, Array(agents.values))
    }

    /// Splits a virtual machine by container. Containers with a compose folder go to that project.
    private func splitVM(_ engine: String, cpu: Double, mem: UInt64, io: Double, containers list: [ContainerUsage], add: (GroupKey, Activity) -> Void) {
        let own = GroupKey(kind: .app, name: engine)
        let cpus = list.map { $0.cores / ncpu }
        let cpuScale = min(1, cpu / max(cpus.reduce(0, +), 1e-9))
        let memScale = min(1, Double(mem) / max(Double(list.reduce(0) { $0 + $1.mem }), 1))
        let ioScale = min(1, io / max(list.reduce(0) { $0 + $1.io }, 1e-9))
        var cpuLeft = cpu, memLeft = mem, ioLeft = io
        for (c, raw) in zip(list, cpus) {
            let cCPU = raw * cpuScale, cMem = UInt64(Double(c.mem) * memScale)
            cpuLeft -= cCPU
            ioLeft -= c.io * ioScale
            memLeft -= min(memLeft, cMem)
            let key = c.workingDir.flatMap { finder.project(in: $0 + "/")?.0 }
                ?? c.composeProject.map { GroupKey(kind: .project, name: $0, path: "compose/\($0)") } ?? own
            add(key, Activity(label: "container \(c.name)", place: "", count: 1, cpu: cCPU, mem: cMem, io: c.io * ioScale))
        }
        add(own, Activity(label: L("\(engine) VM (ส่วนที่แยกตาม container ไม่ได้)", "\(engine) VM (not attributable to a container)"), place: "", count: 1, cpu: max(0, cpuLeft), mem: memLeft, io: max(0, ioLeft)))
    }
}
