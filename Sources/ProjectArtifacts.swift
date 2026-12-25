import Foundation
import Darwin

/// Which files this user's processes have open right now.
struct OpenFiles: Sendable {
    private struct Entry: Sendable {
        let command: String
        let path: String
        let isWorkingDirectory: Bool
    }
    private static let runtimes = ["node", "npm", "pnpm", "yarn", "bun", "deno", "cargo", "rustc", "swift", "swift-build", "xcodebuild", "ruby", "pod"]
    private let entries: [Entry]

    /// Returns nil when the list cannot be read, so callers can refuse to delete.
    static func snapshot() -> OpenFiles? {
        let res = SystemMetrics.runProcess("/usr/sbin/lsof", args: ["-n", "-P", "-w", "-u", "\(getuid())", "-Fcfn"], timeoutSeconds: 20)
        guard res.succeeded else { return nil }
        var entries: [Entry] = []
        var command = ""
        var isWorkingDirectory = false
        for line in res.stdout.split(separator: "\n") {
            if line.first == "c" { command = String(line.dropFirst()) }
            if line.first == "f" { isWorkingDirectory = line == "fcwd" }
            if line.first == "n", line.dropFirst().first == "/" {
                entries.append(Entry(command: command, path: unescaped(line.dropFirst()).lowercased(), isWorkingDirectory: isWorkingDirectory))
            }
        }
        return entries.isEmpty ? nil : OpenFiles(entries: entries)
    }

    /// `lsof` writes a backslash twice, and hidden characters such as a right-to-left mark as `\xe2\x80\x8f`.
    static func unescaped(_ text: Substring) -> String {
        guard text.contains("\\") else { return String(text) }
        let bytes = Array(text.utf8)
        var out: [UInt8] = []
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x5C, i + 1 < bytes.count, bytes[i + 1] == 0x5C {
                out.append(0x5C)
                i += 2
            } else if bytes[i] == 0x5C, i + 3 < bytes.count, bytes[i + 1] == 0x78,
                      let byte = UInt8(String(decoding: bytes[(i + 2)...(i + 3)], as: UTF8.self), radix: 16) {
                out.append(byte)
                i += 4
            } else {
                out.append(bytes[i])
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The kernel reports resolved paths, such as /private/var for /var, and the default volume ignores case.
    fileprivate static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path.lowercased() }
        defer { free(resolved) }
        return String(cString: resolved).lowercased()
    }

    /// Name of a process with an open file, a loaded library or its working directory inside `path`.
    func holder(of path: String) -> String? {
        let path = Self.canonical(path)
        return entries.first { $0.path == path || $0.path.hasPrefix(path + "/") }?.command
    }
}

extension OpenFiles {
    /// A dev server or build running in the project. It may have loaded its modules and closed the files.
    func builder(in directory: String, commands: [String] = runtimes) -> String? {
        let directory = Self.canonical(directory)
        return entries.first { entry in
            entry.isWorkingDirectory
                && (entry.path == directory || entry.path.hasPrefix(directory + "/"))
                && commands.contains { entry.command == $0 || entry.command.hasPrefix($0 + " ") }
        }?.command
    }
}

/// Dependency and build folders inside projects. A folder qualifies only if a file next to it lets a
/// command rebuild it exactly, so rendered output, virtual environments and hand-made folders never do.
enum ProjectArtifacts {
    static let idPrefix = "project:"

    /// Folder name → the files that can recreate it, and how.
    private static let rules: [String: [(manifest: String, command: String)]] = [
        "node_modules": [
            ("package-lock.json", "npm ci"),
            ("npm-shrinkwrap.json", "npm ci"),
            ("pnpm-lock.yaml", "pnpm install --frozen-lockfile"),
            ("yarn.lock", "yarn install"),
            ("bun.lock", "bun install"),
            ("bun.lockb", "bun install")
        ],
        "Pods": [("Podfile.lock", "pod install")],
        ".build": [("Package.resolved", "swift build")],
        "target": [("Cargo.lock", "cargo build")]
    ]

    private static let maxDepth = 7

    static var defaultRoots: [String] {
        DiskMapScanner.workFolders().map { "\(CleanerEngine.homeDir)/\($0)" }
    }

    private static func fileType(_ path: String) -> mode_t? {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_uid == getuid() ? st.st_mode & S_IFMT : nil
    }

    /// Builds the target only if the folder qualifies at this moment. Also used right before deleting.
    static func target(forPath path: String, roots: [String] = defaultRoots) -> CleanupTarget? {
        guard !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }), !path.contains("//"),
              !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }), // `lsof` output would not match it
              let root = roots.first(where: { path.hasPrefix($0 + "/") }) else { return nil }
        // Every folder from the project root down must be a real folder owned by this user, not a link
        var current = root
        guard fileType(current) == S_IFDIR else { return nil }
        for part in path.dropFirst(root.count + 1).split(separator: "/") {
            current += "/\(part)"
            guard fileType(current) == S_IFDIR else { return nil }
        }
        let parent = (path as NSString).deletingLastPathComponent
        let folder = (path as NSString).lastPathComponent
        guard let rule = rules[folder]?.first(where: { fileType("\(parent)/\($0.manifest)") == S_IFREG }),
              !isTracked(folder, in: parent) else { return nil }
        return CleanupTarget(
            id: idPrefix + path,
            paths: [path],
            guardRules: [ProcessGuardRule(label: (parent as NSString).lastPathComponent, commExact: [], argsContains: [path + "/"])],
            action: .removeDirectoryContentsOrItem,
            defaultSelected: false,
            includeInAutoClean: false,
            recoveryCostKey: "command",
            title: String(path.dropFirst((root as NSString).deletingLastPathComponent.count + 1)),
            restoreCommand: rule.command,
            restoreDirectory: parent
        )
    }

    static func target(forID id: String) -> CleanupTarget? {
        id.hasPrefix(idPrefix) ? target(forPath: String(id.dropFirst(idPrefix.count))) : nil
    }

    /// True when Git tracks files in the folder, or when a repository exists but cannot be asked.
    private static func isTracked(_ folder: String, in parent: String) -> Bool {
        var dir = parent
        var insideRepository = false
        while dir != "/", !dir.isEmpty {
            if FileManager.default.fileExists(atPath: "\(dir)/.git") { insideRepository = true; break }
            dir = (dir as NSString).deletingLastPathComponent
        }
        guard insideRepository else { return false }
        let res = SystemMetrics.runProcess(
            "/usr/bin/git",
            args: ["-c", "core.fsmonitor=false", "-C", parent, "ls-files", "-z", "--", folder],
            timeoutSeconds: 15
        )
        return !res.succeeded || !res.stdout.isEmpty
    }

    static func find(roots: [String] = defaultRoots) -> [CleanupTarget] {
        var found: [CleanupTarget] = []
        var seen = Set<String>()
        // Never descends into hidden folders, dependencies or a folder that is already a target
        func visit(_ dir: String, depth: Int, root: String) {
            for name in DiskMapScanner.subfolders(of: dir) {
                let path = "\(dir)/\(name)"
                if rules[name] != nil {
                    // The default volume ignores case, so two root names can be the same folder
                    if seen.insert(path.lowercased()).inserted, let target = target(forPath: path, roots: [root]) { found.append(target) }
                    if name == "node_modules" || name == "Pods" || name == ".build" { continue }
                }
                if name.hasPrefix(".") || depth >= maxDepth { continue }
                visit(path, depth: depth + 1, root: root)
            }
        }
        for root in roots where fileType(root) == S_IFDIR { visit(root, depth: 1, root: root) }
        return found
    }
}
