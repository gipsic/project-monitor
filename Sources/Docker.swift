import Foundation
import Darwin

struct ContainerUsage {
    let name: String
    let composeProject: String?
    let workingDir: String?
    let cores: Double
    let mem: UInt64
    var io: Double = 0      // bytes per second
}

/// Finds container engines and recognises the process that runs each one's virtual machine.
enum DockerEngines {
    struct Source: Equatable { let engine: String; let socket: String }

    static func engineName(socket: String) -> String {
        if socket.contains("/.orbstack/") { return "OrbStack" }
        if socket.contains("/.colima/") || socket.contains("/colima/") || socket.contains("/.lima/") { return "Colima" }
        if socket.contains("/.rd/") { return "Rancher Desktop" }
        return "Docker"
    }

    static func discover(home: String) -> [Source] {
        let fm = FileManager.default
        var paths = ["\(home)/.docker/run/docker.sock", "\(home)/.orbstack/run/docker.sock", "\(home)/.rd/docker.sock"]
        for base in ["\(home)/.colima", "\(home)/.config/colima"] {
            for profile in (try? fm.contentsOfDirectory(atPath: base)) ?? [] { paths.append("\(base)/\(profile)/docker.sock") }
        }
        // Every `docker context` that points at a local socket.
        let meta = "\(home)/.docker/contexts/meta"
        for dir in (try? fm.contentsOfDirectory(atPath: meta)) ?? [] {
            guard let d = fm.contents(atPath: "\(meta)/\(dir)/meta.json"),
                  let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  let host = ((j["Endpoints"] as? [String: Any])?["docker"] as? [String: Any])?["Host"] as? String,
                  host.hasPrefix("unix://") else { continue }
            paths.append(String(host.dropFirst(7)))
        }
        paths.append("/var/run/docker.sock")
        var seen = Set<String>()
        return paths.compactMap { p in
            let real = URL(fileURLWithPath: p).resolvingSymlinksInPath().path
            guard fm.fileExists(atPath: real), seen.insert(real).inserted else { return nil }
            return Source(engine: engineName(socket: real), socket: real)
        }
    }

    static func owner(process: String, args: [String], group: GroupKey, ownerProcess: String, running: [String]) -> String? {
        if group.name == "OrbStack" { return process.hasPrefix("OrbStack Helper") || process == "com.apple.Virtualization.VirtualMachine" ? "OrbStack" : nil }
        guard process == "com.apple.Virtualization.VirtualMachine" || process.hasPrefix("qemu-system-") else { return nil }
        if ["Docker", "Rancher Desktop"].contains(group.name) { return group.name }
        if ["limactl", "colima"].contains(ownerProcess) || args.contains(where: { $0.contains("/.colima/") || $0.contains("/colima/_lima/") }) { return "Colima" }
        // macOS did not name an owner: only safe to assign when a single engine is running.
        return group == .macOS && running.count == 1 ? running[0] : nil
    }
}

/// Reads container stats from the Docker socket on its own queue. The daemon can take many
/// seconds to answer during a build, so a slow answer must never delay the process sample.
final class DockerPoller {
    struct State { var engine: String; var containers: [ContainerUsage] = []; var error: String? }

    private let home: String
    private let queue = DispatchQueue(label: "docker.poll", qos: .utility)
    private let lock = NSLock()
    private var state: [State] = []
    private var busy = false
    private var lastPoll = Date.distantPast
    private typealias Counters = (cpu: Double, system: Double, io: Double, at: Date)
    private var lastCounters: [String: Counters] = [:]

    init(home: String = NSHomeDirectory()) { self.home = home }

    /// One entry per engine that is running.
    func current() -> [State] { lock.lock(); defer { lock.unlock() }; return state }

    func poll() {
        lock.lock()
        let skip = busy || Date().timeIntervalSince(lastPoll) < 5
        if !skip { busy = true; lastPoll = Date() }
        lock.unlock()
        guard !skip else { return }
        queue.async { [self] in
            let s = readAll()
            lock.lock(); state = s; busy = false; lock.unlock()
        }
    }

    func readAll() -> [State] {
        let sources = DockerEngines.discover(home: home)
        var out = [State?](repeating: nil, count: sources.count)
        let l = NSLock()
        DispatchQueue.concurrentPerform(iterations: sources.count) { i in
            let s = read(sources[i])
            l.lock(); out[i] = s; l.unlock()
        }
        // Several Colima profiles count as one engine.
        var merged: [State] = []
        for s in out.compactMap({ $0 }) {
            if let i = merged.firstIndex(where: { $0.engine == s.engine }) {
                merged[i].containers += s.containers
                merged[i].error = merged[i].error ?? s.error
            } else { merged.append(s) }
        }
        return merged
    }

    /// nil when the engine is not running.
    private func read(_ src: DockerEngines.Source) -> State? {
        let get = { (path: String, timeout: Int) in self.get(src.socket, path, timeout: timeout) }
        let (data, failure) = get("/containers/json", 10)
        guard let data, let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            // Connection refused means the engine is not running, which is not an error to report.
            return failure == .refused ? nil : State(engine: src.engine, error: L("\(src.engine) ไม่ตอบภายใน 10 วินาที", "\(src.engine) did not answer within 10 seconds"))
        }
        var results = [ContainerUsage?](repeating: nil, count: list.count)
        var counters: [String: Counters] = [:]
        let l = NSLock()
        DispatchQueue.concurrentPerform(iterations: list.count) { i in
            let c = list[i]
            guard let id = c["Id"] as? String,
                  let d = get("/containers/\(id)/stats?stream=false&one-shot=true", 20).0,
                  let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                  let cs = j["cpu_stats"] as? [String: Any],
                  let cu = (cs["cpu_usage"] as? [String: Any])?["total_usage"] as? NSNumber
            else { return }
            let sys = (cs["system_cpu_usage"] as? NSNumber)?.doubleValue ?? 0
            let online = (cs["online_cpus"] as? NSNumber)?.doubleValue ?? 1
            let ms = j["memory_stats"] as? [String: Any]
            let usage = (ms?["usage"] as? NSNumber)?.uint64Value ?? 0
            let cache = ((ms?["stats"] as? [String: Any])?["inactive_file"] as? NSNumber)?.uint64Value ?? 0
            let labels = c["Labels"] as? [String: String] ?? [:]
            let name = (c["Names"] as? [String])?.first.map { String($0.drop { $0 == "/" }) } ?? String(id.prefix(12))
            l.lock(); defer { l.unlock() }
            let blk = (j["blkio_stats"] as? [String: Any])?["io_service_bytes_recursive"] as? [[String: Any]] ?? []
            let io = blk.filter { ["read", "write"].contains(($0["op"] as? String)?.lowercased()) }
                .reduce(0.0) { $0 + (($1["value"] as? NSNumber)?.doubleValue ?? 0) }
            let now = Date()
            var cores = 0.0, ioRate = 0.0
            if let old = previous(id), sys > old.system {
                cores = max(0, (cu.doubleValue - old.cpu) / (sys - old.system) * online)
                ioRate = max(0, io - old.io) / max(now.timeIntervalSince(old.at), 0.001)
            }
            counters[id] = (cu.doubleValue, sys, io, now)
            results[i] = ContainerUsage(name: name,
                                        composeProject: labels["com.docker.compose.project"],
                                        workingDir: labels["com.docker.compose.project.working_dir"],
                                        cores: cores, mem: usage > cache ? usage - cache : 0, io: ioRate)
        }
        lock.lock(); lastCounters.merge(counters) { $1 }; lock.unlock()
        let ok = results.compactMap { $0 }
        let missing = list.count - ok.count
        return State(engine: src.engine, containers: ok, error: missing > 0 ? L("อ่าน stats ไม่ได้ \(missing) จาก \(list.count) container", "No stats for \(missing) of \(list.count) containers") : nil)
    }

    private func previous(_ id: String) -> Counters? {
        lock.lock(); defer { lock.unlock() }
        return lastCounters[id]
    }

    private enum Failure { case refused, timeout }

    private func get(_ socketPath: String, _ path: String, timeout: Int) -> (Data?, Failure?) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return (nil, .refused) }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return (nil, .refused) }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else { return (nil, .refused) }

        // HTTP/1.0: the server closes the connection after the body and does not chunk it.
        let req = Array("GET \(path) HTTP/1.0\r\nHost: docker\r\n\r\n".utf8)
        guard send(fd, req, req.count, 0) == req.count else { return (nil, .refused) }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            if n == 0 { break }
            if n < 0 { return (nil, .timeout) }
            data.append(contentsOf: buf[0..<n])
        }
        guard let head = data.range(of: Data("\r\n\r\n".utf8)) else { return (nil, .timeout) }
        return (data.subdata(in: head.upperBound..<data.endIndex), nil)
    }
}
