import Foundation

/// A folder that the project's own tools can create again.
struct CleanItem: Identifiable, Equatable {
    let path: String
    let size: FolderSize
    /// false for build output, which can hold a release someone still needs.
    let suggested: Bool
    var id: String { path }
}

enum Cleaner {
    /// Folder name -> files next to it, one of which must exist. Without them nothing could recreate the folder.
    private static let known: [String: [String]] = [
        "node_modules": ["package.json"], ".next": ["package.json"], ".nuxt": ["package.json"], ".svelte-kit": ["package.json"],
        ".turbo": ["package.json"], ".parcel-cache": ["package.json"], "Pods": ["Podfile"],
        "dist": ["package.json", "pyproject.toml"],
        "build": ["package.json", "build.gradle", "build.gradle.kts", "Podfile", "pubspec.yaml", "CMakeLists.txt"],
        ".gradle": ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"],
        ".build": ["Package.swift"], "target": ["Cargo.toml", "pom.xml"], ".dart_tool": ["pubspec.yaml"],
        "__pycache__": [], ".pytest_cache": [], ".mypy_cache": [], ".ruff_cache": [],
    ]
    private static let output: Set<String> = ["dist", "build", "target"]

    /// Largest first. Only folders that Git ignores and that hold no tracked file.
    static func find(in project: String) -> [CleanItem] {
        var out: [CleanItem] = []
        func walk(_ dir: String, _ depth: Int) {
            guard depth < 12, let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
            for name in names where name != ".git" {
                let path = "\(dir)/\(name)"
                guard isFolder(path) else { continue }
                if known[name] != nil {
                    if canRecreate(path), let s = FolderSize.measure(path), s.total > 1_000_000 {
                        out.append(CleanItem(path: path, size: s, suggested: !output.contains(name)))
                    }
                    if name == "node_modules" { continue }
                    if out.last?.path == path { continue }
                }
                walk(path, depth + 1)
            }
        }
        walk(project, 0)
        return out.sorted { $0.size.own > $1.size.own }
    }

    static func canRecreate(_ path: String) -> Bool {
        let p = path as NSString, dir = p.deletingLastPathComponent, name = p.lastPathComponent
        guard isFolder(path), let near = known[name],
              near.isEmpty || near.contains(where: { FileManager.default.fileExists(atPath: "\(dir)/\($0)") }) else { return false }
        guard git(dir, ["check-ignore", "-q", "--", name]) != nil, let tracked = git(dir, ["--literal-pathspecs", "ls-files", "--", name]) else { return false }
        return tracked.isEmpty
    }

    /// Checks each folder again, then moves it to the Trash. Returns the ones that were not moved.
    static func clean(_ paths: [String], trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> [String] {
        paths.filter { p in
            guard canRecreate(p) else { return true }
            do { try trash(URL(fileURLWithPath: p)); return false } catch { return true }
        }
    }

    /// A real folder, not a link to one.
    private static func isFolder(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }

    /// /usr/bin/git opens an installer when the developer tools are missing, so it is only used when they are there.
    static let gitPath: String? = {
        let fm = FileManager.default
        if let p = ["/opt/homebrew/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git",
                    "/Applications/Xcode.app/Contents/Developer/usr/bin/git"].first(where: { fm.isExecutableFile(atPath: $0) }) { return p }
        return nil
    }()

    /// Output of a git command, or nil when it fails.
    private static func git(_ dir: String, _ args: [String]) -> String? {
        guard let gitPath else { return nil }
        let t = Process(), pipe = Pipe()
        t.executableURL = URL(fileURLWithPath: gitPath)
        t.arguments = ["-c", "core.fsmonitor=false", "-C", dir] + args
        t.standardOutput = pipe
        t.standardError = FileHandle.nullDevice
        t.standardInput = FileHandle.nullDevice
        guard (try? t.run()) != nil else { return nil }
        let d = pipe.fileHandleForReading.readDataToEndOfFile()
        t.waitUntilExit()
        return t.terminationStatus == 0 ? String(decoding: d, as: UTF8.self) : nil
    }
}

/// State of the Clean list under one project.
final class CleanStore: ObservableObject {
    @Published private(set) var project: String?
    @Published private(set) var items: [CleanItem]?      // nil while searching
    @Published var chosen: Set<String> = []
    @Published private(set) var moving = false
    @Published private(set) var message: String?

    func open(_ p: String) {
        project = p; items = nil; chosen = []; message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let found = Cleaner.find(in: p)
            DispatchQueue.main.async {
                guard self.project == p, self.items == nil else { return }
                self.items = found
                self.chosen = Set(found.filter { $0.suggested }.map { $0.path })
            }
        }
    }

    func close() { if !moving { project = nil } }

    func preview(_ p: String, _ list: [CleanItem]) {
        project = p; items = list; chosen = Set(list.filter { $0.suggested }.map { $0.path })
    }

    func clean(done: @escaping () -> Void) {
        let paths = (items ?? []).map { $0.path }.filter(chosen.contains)
        guard !paths.isEmpty, !moving else { return }
        moving = true
        DispatchQueue.global(qos: .userInitiated).async {
            let left = Set(Cleaner.clean(paths))
            DispatchQueue.main.async {
                self.moving = false
                self.items = self.items?.filter { !self.chosen.contains($0.path) || left.contains($0.path) }
                self.chosen = []
                let moved = paths.count - left.count
                self.message = left.isEmpty
                    ? L("ย้ายลง Trash แล้ว \(moved) folder พื้นที่จะได้คืนเมื่อล้าง Trash", "Moved \(moved) to the Trash. Empty the Trash to get the space back.")
                    : L("ย้ายลง Trash แล้ว \(moved) folder ย้ายไม่ได้ \(left.count)", "Moved \(moved) to the Trash. \(left.count) could not be moved.")
                done()
            }
        }
    }
}
