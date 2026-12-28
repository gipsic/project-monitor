import Foundation
import Darwin

struct FolderSize: Codable, Equatable {
    /// Space of all files, the way Finder and `du` count it.
    var total: UInt64
    /// Space that no other file shares. APFS copies share their blocks until one of them changes, so
    /// a folder of copies can look huge and still free almost nothing when it is deleted.
    var own: UInt64
    var at: Date

    /// nil when the folder cannot be read. Follows no symlinks and stays on one volume.
    static func measure(_ path: String) -> FolderSize? {
        guard access(path, R_OK) == 0, let c = strdup(path) else { return nil }
        defer { free(c) }
        var argv: [UnsafeMutablePointer<CChar>?] = [c, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else { return nil }
        defer { fts_close(fts) }
        var size = FolderSize(total: 0, own: 0, at: Date())
        var linked = Set<UInt64>()
        while let e = fts_read(fts) {
            let info = Int32(e.pointee.fts_info)
            if info == FTS_DNR, e.pointee.fts_level == 0 { return nil }
            guard info == FTS_F, let st = e.pointee.fts_statp else { continue }
            if st.pointee.st_nlink > 1, !linked.insert(st.pointee.st_ino).inserted { continue }
            let bytes = UInt64(max(0, st.pointee.st_blocks)) * 512
            size.total += bytes
            size.own += min(bytes, privateBytes(e.pointee.fts_accpath) ?? bytes)
        }
        return size
    }

    private static func privateBytes(_ path: UnsafePointer<CChar>) -> UInt64? {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var buf = [UInt8](repeating: 0, count: 16)      // UInt32 length, then Int64 size
        guard getattrlist(path, &list, &buf, buf.count, UInt32(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED)) == 0 else { return nil }
        return buf.withUnsafeBytes { r in
            r.loadUnaligned(as: UInt32.self) >= 12 ? UInt64(max(0, r.loadUnaligned(fromByteOffset: 4, as: Int64.self))) : nil
        }
    }
}

/// Places where developer tools keep data. macOS shows most of them only as "System Data".
struct StoragePlace: Identifiable {
    let name: String
    let path: String
    var hint: String?
    var id: String { path }

    static func all(home h: String = NSHomeDirectory()) -> [StoragePlace] {
        let temp = (NSTemporaryDirectory() as NSString).deletingLastPathComponent
        let list: [StoragePlace] = [
            .init(name: "Docker Desktop", path: "\(h)/Library/Containers/com.docker.docker", hint: "docker system df"),
            .init(name: "OrbStack", path: "\(h)/Library/Group Containers/HUAQ24HBR6.dev.orbstack", hint: "docker system df"),
            .init(name: "Colima", path: "\(h)/.colima", hint: "docker system df"),
            .init(name: "Lima", path: "\(h)/.lima"),
            .init(name: "iOS Simulator", path: "\(h)/Library/Developer/CoreSimulator", hint: "xcrun simctl delete unavailable"),
            .init(name: "iOS Simulator runtimes", path: "/Library/Developer/CoreSimulator", hint: "Xcode > Settings > Components"),
            .init(name: "Xcode DerivedData", path: "\(h)/Library/Developer/Xcode/DerivedData"),
            .init(name: "Xcode Archives", path: "\(h)/Library/Developer/Xcode/Archives"),
            .init(name: "Xcode DeviceSupport", path: "\(h)/Library/Developer/Xcode/iOS DeviceSupport"),
            .init(name: "Android SDK", path: "\(h)/Library/Android"),
            .init(name: "Android Emulator", path: "\(h)/.android"),
            .init(name: "Gradle", path: "\(h)/.gradle"),
            .init(name: "Maven", path: "\(h)/.m2"),
            .init(name: "npm cache", path: "\(h)/.npm", hint: "npm cache clean --force"),
            .init(name: "pnpm store", path: "\(h)/Library/pnpm", hint: "pnpm store prune"),
            .init(name: "Bun", path: "\(h)/.bun"),
            .init(name: "Node (nvm)", path: "\(h)/.nvm", hint: "nvm uninstall <version>"),
            .init(name: "Cargo", path: "\(h)/.cargo"),
            .init(name: "Rust toolchains", path: "\(h)/.rustup", hint: "rustup toolchain list"),
            .init(name: "Go", path: "\(h)/go", hint: "go clean -modcache"),
            .init(name: "Homebrew", path: "/opt/homebrew", hint: "brew cleanup"),
            .init(name: "Ollama models", path: "\(h)/.ollama", hint: "ollama list"),
            .init(name: "Claude Code", path: "\(h)/.claude"),
            .init(name: L("Claude Code ไฟล์ temp", "Claude Code temporary files"), path: "/private/tmp/claude-\(getuid())"),
            .init(name: "Claude app", path: "\(h)/Library/Application Support/Claude"),
            .init(name: L("Cache ของ app", "App caches"), path: "\(h)/Library/Caches"),
            .init(name: L("Cache ของ command line", "Command line caches"), path: "\(h)/.cache"),
            .init(name: L("ไฟล์ temp", "Temporary files"), path: temp),
            .init(name: "Swap", path: "/private/var/vm"),
        ]
        return list.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// Measures folders one at a time at background priority and remembers the results.
final class SpaceStore: ObservableObject {
    @Published private(set) var sizes: [String: FolderSize] = [:]
    @Published private(set) var waiting: Set<String> = []
    @Published private(set) var failed: Set<String> = []
    private let queue = DispatchQueue(label: "space", qos: .background)
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        if let d = defaults?.data(forKey: "folderSizes"),
           let s = try? JSONDecoder().decode([String: FolderSize].self, from: d) { sizes = s }
    }

    func preview(_ s: [String: FolderSize]) { sizes = s }

    func measure(_ paths: [String]) {
        for p in paths where waiting.insert(p).inserted {
            queue.async { [weak self] in
                let r = FolderSize.measure(p)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.waiting.remove(p)
                    if let r { self.sizes[p] = r; self.failed.remove(p) } else { self.sizes[p] = nil; self.failed.insert(p) }
                    self.defaults?.set(try? JSONEncoder().encode(self.sizes), forKey: "folderSizes")
                }
            }
        }
    }

    /// Measures projects that have no recent result. Folders that macOS protects are
    /// left out, because reading them shows a permission request that nobody asked for.
    func measureStale(_ paths: [String], olderThan age: TimeInterval = 86400) {
        let h = NSHomeDirectory()
        measure(paths.filter { p in
            p.hasPrefix("/") && !failed.contains(p) && !["Desktop", "Documents", "Downloads"].contains { p.hasPrefix("\(h)/\($0)/") }
                && (sizes[p].map { $0.at.timeIntervalSinceNow < -age } ?? true)
        })
    }

    /// Every project in the project folders, plus those that are running from elsewhere.
    static func projects(running: [String]) -> [String] {
        let fm = FileManager.default
        var out = Set(running.filter { $0.hasPrefix("/") })
        for f in ProjectFinder.folders() {
            if fm.fileExists(atPath: f + "/.git") { out.insert(f); continue }
            for name in (try? fm.contentsOfDirectory(atPath: f)) ?? [] where !name.hasPrefix(".") && !name.contains(".app") {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: "\(f)/\(name)", isDirectory: &isDir), isDir.boolValue { out.insert("\(f)/\(name)") }
            }
        }
        return out.sorted()
    }
}
