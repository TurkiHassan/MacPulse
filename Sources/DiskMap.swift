import Foundation
import Darwin

/// Fixed order: each category keeps its colour and its place in the bar whatever the sizes are.
enum DiskCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case projects
    case apps
    case xcode
    case caches
    case aiTools

    var id: String { rawValue }
}

struct DiskLocation: Sendable {
    let category: DiskCategory
    let title: String
    let path: String
}

struct DiskItem: Identifiable, Codable, Sendable {
    let category: DiskCategory
    let title: String
    let path: String
    let bytes: UInt64

    var id: String { path }
}

struct DiskMap: Codable, Sendable {
    let scannedAt: Date
    let items: [DiskItem]

    func total(_ category: DiskCategory) -> UInt64 {
        items.filter { $0.category == category }.reduce(0) { $0 + $1.bytes }
    }

    var measuredBytes: UInt64 { items.reduce(0) { $0 + $1.bytes } }
}

/// Read-only. Nothing in this file writes to, moves or deletes what it measures.
enum DiskMapScanner {
    static let runtimesPath = "simctl://runtimes"
    /// Folders that hold many projects, so each project inside is listed on its own.
    private static let projectRoots: Set<String> = ["developer", "dev", "projects", "code", "src", "repos", "github", "workspace"]
    /// Personal folders. Reading most of them needs a macOS permission, and none of them is MacPulse's business.
    private static let personalFolders: Set<String> = [
        "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Library", "Applications", ".Trash"
    ]

    /// Folders the user made in their home folder, such as ~/dev.
    static func workFolders(home: String = CleanerEngine.homeDir, children: (String) -> [String] = subfolders) -> [String] {
        children(home).filter { !$0.hasPrefix(".") && !personalFolders.contains($0) }
    }

    /// Folders guarded by a macOS privacy prompt. They stay unmeasured rather than triggering one.
    private static let guardedAppSupport: Set<String> = [
        "AddressBook", "CallHistoryDB", "CallHistoryTransactions", "com.apple.TCC", "MobileSync",
        "Knowledge", "com.apple.sharedfilelist", "FileProvider", "CloudDocs", "DifferentialPrivacy"
    ]

    /// Every place that is measured. No path contains another, so nothing is counted twice.
    static func locations(home: String = CleanerEngine.homeDir, children: (String) -> [String] = subfolders) -> [DiskLocation] {
        var list: [DiskLocation] = []
        func add(_ category: DiskCategory, _ path: String, _ title: String? = nil) {
            list.append(DiskLocation(category: category, title: title ?? (path as NSString).lastPathComponent, path: path))
        }

        for folder in workFolders(home: home, children: children) {
            let path = "\(home)/\(folder)"
            if projectRoots.contains(folder.lowercased()) {
                for child in children(path) { add(.projects, "\(path)/\(child)") }
            } else {
                add(.projects, path)
            }
        }

        for app in children("/Applications") { add(.apps, "/Applications/\(app)", app.replacingOccurrences(of: ".app", with: "")) }
        add(.apps, "\(home)/Applications")
        for app in children("\(home)/Library/Application Support") where !guardedAppSupport.contains(app) {
            add(.apps, "\(home)/Library/Application Support/\(app)")
        }

        add(.xcode, "\(home)/Library/Developer/CoreSimulator")
        add(.xcode, "\(home)/Library/Developer/Xcode/DerivedData")
        add(.xcode, "\(home)/Library/Developer/Xcode/iOS DeviceSupport")
        add(.xcode, "\(home)/Library/Developer/Xcode/Archives")
        add(.xcode, "/Library/Developer/CoreSimulator")
        add(.xcode, "/Library/Developer/CommandLineTools")

        add(.caches, "\(home)/Library/Caches")
        add(.caches, "/opt/homebrew", "Homebrew")
        add(.caches, "\(home)/Library/pnpm")
        add(.caches, "\(home)/Library/Android")
        add(.caches, "\(home)/Library/Python", "Python")
        for name in children(home) where name.hasPrefix(".") && !personalFolders.contains(name) {
            let isAI = [".claude", ".codex", ".gemini", ".t3", ".ollama", ".lmstudio", ".cursor", ".opencode"]
                .contains { name == $0 || name.hasPrefix($0 + "_") || name.hasPrefix($0 + "-") }
            add(isAI ? .aiTools : .caches, "\(home)/\(name)")
        }
        return list
    }

    static func subfolders(of path: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        return names.filter { name in
            var st = stat()
            return lstat("\(path)/\(name)", &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
        }.sorted()
    }

    struct Measurement: Sendable {
        var bytes: UInt64 = 0
        var items = 0
        var containsGit = false
        var containsModels = false
        /// A Python environment, which no command here restores.
        var containsEnvironment = false
        /// False when part of the folder could not be read, so nobody knows what is in it.
        var isComplete = true
        var identity: FileIdentity? = nil
    }

    /// Tells whether a path still leads to the same folder.
    struct FileIdentity: Sendable, Equatable {
        let device: dev_t
        let inode: ino_t

        init?(_ path: String) {
            var st = stat()
            guard lstat(path, &st) == 0 else { return nil }
            device = st.st_dev
            inode = st.st_ino
        }
    }

    /// Walks `path`, or returns nil if it is missing, is a symlink, or the walk was cancelled.
    /// Stays on one volume, never follows symlinks and counts a hard-linked file once.
    static func measure(_ path: String, isCancelled: () -> Bool = { false }) -> Measurement? {
        var root = stat()
        guard lstat(path, &root) == 0, (root.st_mode & S_IFMT) != S_IFLNK else { return nil }
        guard let cPath = strdup(path) else { return nil }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let stream = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return nil }
        defer { fts_close(stream) }

        var result = Measurement()
        result.identity = FileIdentity(path)
        var visited = 0
        var hardLinks = Set<UInt64>()
        while true {
            errno = 0
            guard let entry = fts_read(stream) else {
                if errno != 0 { result.isComplete = false }
                break
            }
            visited += 1
            if visited % 2048 == 0, isCancelled() { return nil }
            let info = Int32(entry.pointee.fts_info)
            if info == FTS_DP { continue }
            // A file that vanished in the meantime is fine. One that cannot be read is not.
            if info == FTS_DNR || info == FTS_ERR || info == FTS_NS, entry.pointee.fts_errno != ENOENT { result.isComplete = false }
            if entry.pointee.fts_level > 0 {
                result.items += 1
                if entry.pointee.fts_namelen == 4, let filePath = entry.pointee.fts_path {
                    let full = String(cString: filePath)
                    if full.hasSuffix("/.git"), CleanerEngine.isRepositoryMarker(full) { result.containsGit = true }
                }
            }
            guard info == FTS_F || info == FTS_D || info == FTS_SL || info == FTS_DEFAULT,
                  let st = entry.pointee.fts_statp?.pointee else { continue }
            if st.st_dev != root.st_dev { result.isComplete = false }
            if info != FTS_SL, let filePath = entry.pointee.fts_path {
                if !result.containsModels { result.containsModels = ModelLibrary.isModelFile(filePath, size: Int(st.st_size), isFolder: info == FTS_D) }
                if entry.pointee.fts_namelen == 10, strcmp(filePath + strlen(filePath) - 10, "pyvenv.cfg") == 0 { result.containsEnvironment = true }
            }
            if info == FTS_F, st.st_nlink > 1, !hardLinks.insert(st.st_ino).inserted { continue }
            result.bytes += UInt64(max(0, st.st_blocks)) * 512
        }
        return result
    }

    static func allocatedSize(of path: String, isCancelled: () -> Bool = { false }) -> UInt64? {
        measure(path, isCancelled: isCancelled)?.bytes
    }

    /// Measures four folders at a time: most of the wait is the disk, not the processor.
    static func scan(progress: @escaping @Sendable (Double) -> Void) async -> DiskMap? {
        let places = locations()
        var items: [DiskItem] = []
        await withTaskGroup(of: DiskItem?.self) { group in
            var next = 0
            var done = 0
            func enqueue() {
                guard next < places.count, !Task.isCancelled else { return }
                let place = places[next]
                next += 1
                group.addTask(priority: .utility) {
                    guard let bytes = allocatedSize(of: place.path, isCancelled: { Task.isCancelled }), bytes > 0 else { return nil }
                    return DiskItem(category: place.category, title: place.title, path: place.path, bytes: bytes)
                }
            }
            for _ in 0..<4 { enqueue() }
            for await item in group {
                if let item { items.append(item) }
                done += 1
                progress(Double(done) / Double(places.count + 1))
                enqueue()
            }
        }
        if Task.isCancelled { return nil }
        let runtimes = SimulatorService.runtimeBytes()
        if runtimes > 0 {
            items.append(DiskItem(category: .xcode, title: "Simulator runtimes", path: runtimesPath, bytes: runtimes))
        }
        if Task.isCancelled { return nil }
        return DiskMap(scannedAt: Date(), items: items.sorted { $0.bytes > $1.bytes })
    }

    // MARK: Last result, so opening the tab does not walk the disk every time

    private static var cachePath: String { "\(CleanerEngine.homeDir)/Library/Caches/com.turki.macpulse.diskmap.json" }

    static func loadCached() -> DiskMap? {
        guard let data = FileManager.default.contents(atPath: cachePath) else { return nil }
        return try? JSONDecoder().decode(DiskMap.self, from: data)
    }

    static func saveCache(_ map: DiskMap) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        try? data.write(to: URL(fileURLWithPath: cachePath), options: .atomic)
        chmod(cachePath, 0o600)
    }
}
