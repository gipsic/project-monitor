import Foundation

/// Decides which project a path belongs to.
/// 1. Inside a project folder (such as ~/Projects), the first level below it is the project.
/// 2. Anywhere else in the home folder, the outermost Git repository is the project.
final class ProjectFinder {
    static let defaultsKey = "projectFolders"
    static let commonNames = ["Projects", "projects", "Developer", "Code", "code", "src", "dev", "work", "workspace",
                              "repos", "git", "GitHub", "Sites", "Documents/GitHub"]

    let home: String
    private var folders: [(path: String, isRepo: Bool)] = []
    private var repoCache: [String: String?] = [:]
    private var refreshedAt = Date.distantPast

    init(home: String = NSHomeDirectory()) { self.home = home }

    /// The folders the user chose, or the common ones that exist.
    static func folders(home: String = NSHomeDirectory()) -> [String] {
        if let saved = UserDefaults.standard.stringArray(forKey: defaultsKey) { return saved }
        var seen = Set<String>()
        return commonNames.compactMap { name in
            let p = "\(home)/\(name)"
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue else { return nil }
            // The disk usually ignores case, so "Projects" and "projects" are one folder.
            return seen.insert(p.lowercased()).inserted ? p : nil
        }
    }

    func refresh() {
        guard Date().timeIntervalSince(refreshedAt) > 30 else { return }
        reload(Self.folders(home: home))
    }

    func reload(_ list: [String]) {
        refreshedAt = Date()
        repoCache = [:]
        folders = list.map { ($0, FileManager.default.fileExists(atPath: $0 + "/.git")) }
            .sorted { $0.0.count > $1.0.count }      // the deepest folder wins
    }

    /// "~/Projects/x/apps/api" -> (x, "apps/api")
    func project(in path: String) -> (GroupKey, String)? {
        guard path.hasPrefix("/") else { return nil }
        if path.contains("/Claude/scratch-workspaces/") {
            return (.claudeScratch, (path as NSString).lastPathComponent)
        }
        let full = path.hasSuffix("/") ? String(path.dropLast()) : path
        for f in folders where full == f.path || full.hasPrefix(f.path + "/") {
            if f.isRepo { return result(f.path, full) }
            guard let first = full.dropFirst(f.path.count + 1).split(separator: "/").first, !first.contains(".app") else { return nil }
            return result("\(f.path)/\(first)", full)
        }
        guard let repo = outermostRepo(full) else { return nil }
        return result(repo, full)
    }

    private func result(_ root: String, _ full: String) -> (GroupKey, String) {
        let parts = full.dropFirst(root.count).split(separator: "/").map(String.init)
        let key = GroupKey(kind: .project, name: (root as NSString).lastPathComponent, path: root)
        if let w = parts.firstIndex(of: "worktrees"), w + 1 < parts.count { return (key, "worktree " + parts[w + 1]) }
        return (key, parts.prefix(3).joined(separator: "/"))
    }

    /// Only looks inside the home folder: a check on a network volume could block sampling.
    private func outermostRepo(_ path: String) -> String? {
        guard path.hasPrefix(home + "/") else { return nil }
        let parts = path.dropFirst(home.count + 1).split(separator: "/").map(String.init)
        // Tools such as ~/.nvm and ~/.oh-my-zsh are Git repositories too, but not projects.
        guard let first = parts.first, !first.hasPrefix("."), first != "Library" else { return nil }
        if let hit = repoCache[path] { return hit }
        var dir = home, found: String?
        for p in parts {
            if p.contains(".app") { break }
            dir += "/" + p
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: dir + "/.git", isDirectory: &isDir) {
                found = isDir.boolValue ? dir : (mainRepo(ofWorktree: dir) ?? dir)
                break
            }
        }
        repoCache[path] = .some(found)
        return found
    }

    /// A linked worktree holds a .git file: "gitdir: /path/to/main/.git/worktrees/name".
    private func mainRepo(ofWorktree dir: String) -> String? {
        guard let s = try? String(contentsOfFile: dir + "/.git", encoding: .utf8), s.hasPrefix("gitdir: /"),
              let r = s.range(of: "/.git/worktrees/") else { return nil }
        return String(s[s.index(s.startIndex, offsetBy: 8)..<r.lowerBound])
    }
}
