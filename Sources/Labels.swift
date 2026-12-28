import Foundation

/// Short names for what a process is doing. Full command lines are never shown,
/// because arguments can hold tokens and passwords.
enum Labels {
    private static let shells: Set<String> = ["zsh", "bash", "sh", "fish", "login"]
    private static let tools: Set<String> = ["git", "go", "cargo", "make", "xcodebuild", "swift", "npm", "pnpm",
                                             "yarn", "docker", "docker-compose", "kubectl", "terraform", "mvn", "gradle", "ollama"]
    private static let vague: Set<String> = ["index", "main", "cli", "server", "bin", "app", "start", "run"]

    private static func base(_ s: String) -> String { (s as NSString).lastPathComponent }

    /// Shells and wrappers: listed under a project, but left out of its one-line summary.
    static func isMinor(_ exe: String) -> Bool { shells.contains(base(exe)) || ["disclaimer", "sleep"].contains(base(exe)) }
    static func isClaude(_ exe: String) -> Bool { base(exe) == "claude" }

    /// Command line AI agents, by program name and by npm or Python package.
    private static let agents = ["claude": "Claude", "codex": "Codex", "gemini": "Gemini", "opencode": "OpenCode", "aider": "Aider",
                                 "cursor-agent": "Cursor", "copilot": "Copilot", "qwen": "Qwen"]
    private static let agentPackages = ["@anthropic-ai/claude-code": "Claude", "@openai/codex": "Codex", "@google/gemini-cli": "Gemini",
                                        "@github/copilot": "Copilot", "@qwen-code/qwen-code": "Qwen", "opencode-ai": "OpenCode"]

    static func agent(exe: String, args: [String]) -> String? {
        if let a = agents[base(exe)] { return a }
        guard isInterpreter(base(exe)), let script = args.dropFirst().first(where: { !$0.hasPrefix("-") }), script.contains("/") else { return nil }
        return agents[base(script)] ?? agentPackages[scriptName(script)]
    }

    private static func isInterpreter(_ n: String) -> Bool {
        ["node", "bun", "deno", "ruby", "php", "tsx"].contains(n) || n.lowercased().hasPrefix("python")
    }

    private static func subcommand(_ args: [String]) -> String? {
        guard args.count > 1 else { return nil }
        return args[1].range(of: "^[a-z][A-Za-z0-9:_-]{0,24}$", options: .regularExpression) != nil ? args[1] : nil
    }

    static func label(exe: String, comm: String, args: [String]) -> String {
        let name = exe.isEmpty ? comm : base(exe)
        if isClaude(exe) { return "Claude session" }

        if isInterpreter(name) {
            // npm rewrites its own title, for example "npm run dev".
            if let t = args.first, t.hasPrefix("npm ") {
                return t.split(separator: " ").prefix(3).joined(separator: " ")
            }
            if let m = args.firstIndex(of: "-m"), m + 1 < args.count { return "\(name) -m \(args[m + 1])" }
            guard let script = args.dropFirst().first(where: { !$0.hasPrefix("-") && $0.contains("/") || hasScriptExtension($0) })
            else { return name }
            return scriptName(script)
        }
        if name == "java" {
            if let j = args.firstIndex(of: "-jar"), j + 1 < args.count { return "java \(base(args[j + 1]))" }
            return "java"
        }
        if name == "docker-buildx" { return args.contains("build") ? "docker buildx build" : "docker buildx" }
        if name == "docker", args.contains("build") { return "docker build" }
        if tools.contains(name), let sub = subcommand(args) { return "\(name) \(sub)" }
        return name
    }

    private static func hasScriptExtension(_ s: String) -> Bool {
        ["js", "mjs", "cjs", "ts", "mts", "py", "rb", "php"].contains((s as NSString).pathExtension)
    }

    private static func scriptName(_ path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        // node_modules/vite/bin/vite.js -> vite, node_modules/@scope/pkg/... -> @scope/pkg
        if let i = parts.lastIndex(of: "node_modules"), i + 1 < parts.count {
            let pkg = parts[i + 1]
            if pkg == ".bin" || pkg == "npm" { return parts.last! }
            if pkg.hasPrefix("@"), i + 2 < parts.count { return "\(pkg)/\(parts[i + 2])" }
            return pkg
        }
        let file = parts.last ?? path
        let stem = (file as NSString).deletingPathExtension
        if vague.contains(stem), parts.count > 1 { return "\(parts[parts.count - 2])/\(file)" }
        return file
    }
}
