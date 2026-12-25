import AppKit
import Darwin

enum CleanupActionKind: Sendable {
    case removeDirectoryContentsOrItem
    case moveToTrash
    case toolNative(command: String, args: [String])
}

struct ProcessGuardRule: Sendable {
    let label: String
    /// Matches executable basename (exact, case-insensitive)
    let commExact: [String]
    /// Matches substrings in full process arguments (case-insensitive)
    let argsContains: [String]
}

struct CleanupTarget: Identifiable, Sendable {
    let id: String
    var paths: [String]
    let guardRules: [ProcessGuardRule]
    let action: CleanupActionKind
    let defaultSelected: Bool
    let includeInAutoClean: Bool
    let recoveryCostKey: String
    /// Set for folders found on disk. Fixed targets take their title from `L10n`.
    var title: String? = nil
    /// Set when nothing recreates the files by itself: the user has to run this.
    var restoreCommand: String? = nil
    var restoreDirectory: String? = nil
    var sizeBytes: UInt64 = 0
    var itemCount: Int = 0
    var activeGuardReason: String? = nil
    var containsGitRepo: Bool = false
    var containsModels: Bool = false
    var containsEnvironment: Bool = false
    var isUnreadable: Bool = false

    var isBlocked: Bool {
        activeGuardReason != nil || containsGitRepo || containsModels || containsEnvironment || isUnreadable
    }

    var isNonEmpty: Bool {
        sizeBytes > 0 || itemCount > 0
    }

    var isProject: Bool { id.hasPrefix(ProjectArtifacts.idPrefix) }

    /// Ready to paste into Terminal.
    var restoreLine: String? {
        guard let restoreCommand else { return nil }
        guard let restoreDirectory else { return restoreCommand }
        return "cd '\(restoreDirectory.replacingOccurrences(of: "'", with: "'\\''"))' && \(restoreCommand)"
    }
}

struct CleanLogRecord: Codable, Sendable {
    let timestamp: String
    let mode: String
    let estimatedFreedBytes: UInt64
    let actualDiskDeltaBytes: Int64
    let cleaned: [String]
    let skipped: [String]
    let errors: [String]
    /// Missing in records written before 2.2
    var restore: [String]? = nil
}

struct CleanResult: Sendable {
    let estimatedFreedBytes: UInt64
    let actualDiskDeltaBytes: Int64
    let cleanedNames: [String]
    let skippedNames: [String]
    let errors: [String]
    var restoreLines: [String] = []

    var hasErrors: Bool { !errors.isEmpty }
    var displayFreedBytes: UInt64 {
        if actualDiskDeltaBytes > 0 {
            return UInt64(actualDiskDeltaBytes)
        }
        return estimatedFreedBytes
    }
}

enum CleanerEngine {
    static var homeDir: String {
        FileManager.default.homeDirectoryForCurrentUser.path
    }

    /// Resolves `/private/var/folders/xx/xxxx` safely even under `launchd`
    static func darwinUserBaseDir() -> String? {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let len = confstr(_CS_DARWIN_USER_TEMP_DIR, &buf, buf.count)
        if len > 0 {
            let bytes = buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
            let tempPath = String(decoding: bytes, as: UTF8.self)
            return URL(fileURLWithPath: tempPath).deletingLastPathComponent().path
        }
        let fallback = FileManager.default.temporaryDirectory
        if fallback.path.contains("/var/folders/") {
            return fallback.deletingLastPathComponent().path
        }
        return nil
    }

    static func buildTargets() -> [CleanupTarget] {
        let home = homeDir
        let userVarBase = darwinUserBaseDir()
        let tempDir = userVarBase.map { "\($0)/T" } ?? NSTemporaryDirectory()
        let cacheVarDir = userVarBase.map { "\($0)/C" }
        let execVarDir = userVarBase.map { "\($0)/X" }

        var targets: [CleanupTarget] = []

        // 1. Chrome code_sign_clone (re-generated `.app` bundles on Chrome update)
        if let xDir = execVarDir {
            targets.append(CleanupTarget(
                id: "chrome_clones",
                paths: ["\(xDir)/com.google.Chrome.code_sign_clone"],
                guardRules: [ProcessGuardRule(label: "Google Chrome", commExact: ["Google Chrome"], argsContains: ["/google chrome.app/"])],
                action: .removeDirectoryContentsOrItem,
                defaultSelected: true,
                includeInAutoClean: true,
                recoveryCostKey: "zero"
            ))
        }

        // 2. uv Python cache — uses official `uv cache prune` (never raw rm on active uv cache!)
        let uvBin = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/uv")
            ? "/opt/homebrew/bin/uv"
            : "\(home)/.local/bin/uv"
        let uvAction: CleanupActionKind = FileManager.default.isExecutableFile(atPath: uvBin)
            ? .toolNative(command: uvBin, args: ["cache", "prune", "--cache-dir", "\(home)/.cache/uv"])
            : .removeDirectoryContentsOrItem
        targets.append(CleanupTarget(
            id: "uv_cache",
            paths: ["\(home)/.cache/uv"],
            guardRules: [
                ProcessGuardRule(label: "uv", commExact: ["uv", "uvx"], argsContains: ["/.cache/uv/", "/uv tool", "uvx "])
            ],
            action: uvAction,
            defaultSelected: true,
            includeInAutoClean: true,
            recoveryCostKey: "redownload"
        ))

        // 3. HyperFrames extract & render temp caches
        var hfPaths = ["\(home)/.cache/hyperframes"]
        if let items = try? FileManager.default.contentsOfDirectory(atPath: tempDir) {
            for item in items where item.hasPrefix("hyperframes-extract-cache-") {
                hfPaths.append((tempDir as NSString).appendingPathComponent(item))
            }
        }
        targets.append(CleanupTarget(
            id: "hyperframes_cache",
            paths: hfPaths,
            guardRules: [
                ProcessGuardRule(label: "HyperFrames", commExact: ["HyperFrames", "hyperframes"], argsContains: ["/hyperframes.app/", "hyperframes"])
            ],
            action: .removeDirectoryContentsOrItem,
            defaultSelected: true,
            includeInAutoClean: true,
            recoveryCostKey: "regenerate"
        ))

        // 4. Blender & Clang system temp caches
        var bcPaths: [String] = []
        if let cDir = cacheVarDir {
            bcPaths.append("\(cDir)/org.blenderfoundation.blender")
            bcPaths.append("\(cDir)/clang")
        }
        targets.append(CleanupTarget(
            id: "blender_clang",
            paths: bcPaths,
            guardRules: [
                ProcessGuardRule(label: "Blender", commExact: ["Blender", "blender"], argsContains: ["/blender.app/"]),
                ProcessGuardRule(label: "Xcode/Clang", commExact: ["Xcode", "xcodebuild", "clang", "swiftc", "swift-frontend"], argsContains: ["/xcode.app/"])
            ],
            action: .removeDirectoryContentsOrItem,
            defaultSelected: true,
            includeInAutoClean: true,
            recoveryCostKey: "rebuild"
        ))

        // 5. Codex cache ONLY (strictly excludes codex-runtimes, .codex/tmp, sessions, auth, skills, memories)
        targets.append(CleanupTarget(
            id: "codex_cache",
            paths: ["\(home)/.codex/cache"],
            guardRules: [
                ProcessGuardRule(label: "Codex", commExact: ["Codex", "codex"], argsContains: ["/codex.app/", "codex "])
            ],
            action: .removeDirectoryContentsOrItem,
            defaultSelected: true,
            includeInAutoClean: true,
            recoveryCostKey: "redownload"
        ))

        // 6. Package manager caches (strictly excludes ~/.npm/_npx; guards npm, npx, brew, pip!)
        targets.append(CleanupTarget(
            id: "pkg_caches",
            paths: [
                "\(home)/Library/Caches/Homebrew",
                "\(home)/Library/Caches/pip",
                "\(home)/Library/Caches/node-gyp",
                "\(home)/.npm/_cacache"
            ],
            guardRules: [
                ProcessGuardRule(label: "Homebrew", commExact: ["brew"], argsContains: ["/homebrew/library/homebrew/brew.rb"]),
                ProcessGuardRule(label: "npm/npx", commExact: ["npm", "npx"], argsContains: ["npm exec", "npx ", "/.npm/_cacache"]),
                ProcessGuardRule(label: "pip", commExact: ["pip", "pip3"], argsContains: ["-m pip "])
            ],
            action: .removeDirectoryContentsOrItem,
            defaultSelected: true,
            includeInAutoClean: true,
            recoveryCostKey: "redownload"
        ))

        // 7. Browser caches (only when browser is closed)
        targets.append(CleanupTarget(
            id: "browser_caches",
            paths: [
                "\(home)/Library/Caches/com.ardia.browser",
                "\(home)/Library/Caches/Google/Chrome"
            ],
            guardRules: [
                ProcessGuardRule(label: "Ardia", commExact: ["Ardia"], argsContains: ["/ardia.app/", "com.ardia.browser"]),
                ProcessGuardRule(label: "Google Chrome", commExact: ["Google Chrome"], argsContains: ["/google chrome.app/"])
            ],
            action: .removeDirectoryContentsOrItem,
            defaultSelected: false,
            includeInAutoClean: true,
            recoveryCostKey: "zero"
        ))

        // 8. Antigravity standalone scratch — OPT-IN ONLY, moves to Trash, blocked if `agy` running or contains `.git`!
        targets.append(CleanupTarget(
            id: "antigravity_scratch",
            paths: ["\(home)/.gemini/antigravity/scratch"],
            guardRules: [
                ProcessGuardRule(label: "Antigravity", commExact: ["Antigravity", "agy"], argsContains: ["/.local/bin/agy", "/antigravity.app/"])
            ],
            action: .moveToTrash,
            defaultSelected: false,
            includeInAutoClean: false,
            recoveryCostKey: "trash_recoverable"
        ))

        // 9. Xcode DerivedData — OPT-IN ONLY, NEVER in auto-clean
        targets.append(CleanupTarget(
            id: "xcode_derived",
            paths: ["\(home)/Library/Developer/Xcode/DerivedData"],
            guardRules: [
                ProcessGuardRule(label: "Xcode", commExact: ["Xcode", "xcodebuild", "swiftc", "swift-frontend"], argsContains: ["/xcode.app/"])
            ],
            action: .removeDirectoryContentsOrItem,
            defaultSelected: false,
            includeInAutoClean: false,
            recoveryCostKey: "rebuild"
        ))

        // 10. Browsers that a command brings back — OPT-IN ONLY, NEVER in auto-clean
        targets.append(CleanupTarget(
            id: "playwright_browsers",
            paths: ["\(home)/Library/Caches/ms-playwright"],
            guardRules: [ProcessGuardRule(label: "Playwright", commExact: [], argsContains: ["/ms-playwright/"])],
            action: .removeDirectoryContentsOrItem,
            defaultSelected: false,
            includeInAutoClean: false,
            recoveryCostKey: "command",
            restoreCommand: "npx playwright install"
        ))

        // 11. Caches of apps that are closed — OPT-IN ONLY, NEVER in auto-clean
        let cachesDir = "\(home)/Library/Caches"
        targets.append(CleanupTarget(
            id: "app_caches",
            paths: DiskMapScanner.subfolders(of: cachesDir).map { "\(cachesDir)/\($0)" }.filter { isAppCachePath($0) && !isAppRunning(bundleID: ($0 as NSString).lastPathComponent) },
            guardRules: [],
            action: .removeDirectoryContentsOrItem,
            defaultSelected: false,
            includeInAutoClean: false,
            recoveryCostKey: "regenerate"
        ))

        return targets
    }

    /// A direct child of ~/Library/Caches that belongs to a third-party app and has no target of its own.
    static func isAppCachePath(_ path: String) -> Bool {
        let prefix = "\(homeDir)/Library/Caches/"
        guard path.hasPrefix(prefix) else { return false }
        let name = String(path.dropFirst(prefix.count))
        let lower = name.lowercased()
        // Apps name their cache after their bundle ID. Any other folder could be someone's own files.
        guard lower.range(of: #"^(com|org|net|io|app|co|dev|me|ai|de|sa|us|uk|fr|jp|eu|tv)(\.[a-z0-9_-]+){2,}$"#, options: .regularExpression) != nil else { return false }
        return lower != "com.ardia.browser" // has a target of its own
            && !["com.apple.", "com.turki.macpulse"].contains { lower.hasPrefix($0) }
            && !["claude", "anthropic", "t3code", "t3tools", "t3-code"].contains { lower.contains($0) }
            && !ModelLibrary.isModelPath(path)
    }

    private static func isAppRunning(bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Drops the paths in use from a target made of many apps, and blocks any other target that is in use.
    private static func applyOpenFiles(_ target: CleanupTarget, _ open: OpenFiles?) -> (paths: [String], reason: String?) {
        guard let open else { return (target.paths, "ps_unavailable") }
        if target.id == "app_caches" { return (target.paths.filter { open.holder(of: $0) == nil }, nil) }
        let builder = target.isProject ? target.restoreDirectory.flatMap { open.builder(in: $0) } : nil
        return (target.paths, builder ?? target.paths.lazy.compactMap { open.holder(of: $0) }.first)
    }

    static func scanTargets(onlyIDs: Set<String>? = nil) -> [CleanupTarget] {
        let liveProcs = SystemMetrics.fetchLiveProcesses()
        var targets = buildTargets()
        if let onlyIDs {
            targets = targets.filter { onlyIDs.contains($0.id) } + onlyIDs.compactMap(ProjectArtifacts.target(forID:))
        } else {
            targets += ProjectArtifacts.find()
        }
        let open = OpenFiles.snapshot()
        for i in targets.indices {
            let usage = applyOpenFiles(targets[i], open)
            targets[i].activeGuardReason = evaluateGuards(targets[i].guardRules, processes: liveProcs) ?? usage.reason
            var totalBytes: UInt64 = 0
            var totalItems = 0
            var hasGit = false
            var kept: [String] = []
            for path in usage.paths {
                let stats = directoryStats(atPath: path)
                // One app with something to protect must not hold back all the others
                if targets[i].id == "app_caches", stats.isProtected { continue }
                kept.append(path)
                totalBytes += stats.bytes
                totalItems += stats.items
                if stats.containsGit { hasGit = true }
                if stats.containsModels { targets[i].containsModels = true }
                if stats.containsEnvironment, targets[i].id != "uv_cache" { targets[i].containsEnvironment = true }
                if !stats.isComplete { targets[i].isUnreadable = true }
            }
            targets[i].paths = kept
            targets[i].sizeBytes = totalBytes
            targets[i].itemCount = totalItems
            targets[i].containsGitRepo = hasGit
        }
        return targets
    }

    /// Acquires an exclusive advisory lock so GUI and `launchd` cleanups never race.
    private static func withCleanupLock<T>(_ body: () -> T) -> T? {
        let lockPath = "\(homeDir)/Library/Caches/com.turki.macpulse.clean.lock"
        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { return nil }
        defer { flock(fd, LOCK_UN) }
        return body()
    }

    /// `confirmed` holds the folders the user saw, by target ID. Anything that turned up later is left alone.
    static func clean(targetIDs: Set<String>, confirmed: [String: [String]]? = nil, dryRun: Bool = false, language: AppLanguage = .ar, modeLabel: String = "MANUAL") -> CleanResult {
        let l = L10n(lang: language)
        guard let result = withCleanupLock({
            performCleanUnlocked(targetIDs: targetIDs, confirmed: confirmed, dryRun: dryRun, l: l, modeLabel: modeLabel)
        }) else {
            return CleanResult(
                estimatedFreedBytes: 0,
                actualDiskDeltaBytes: 0,
                cleanedNames: [],
                skippedNames: [l.t("عملية تنظيف أخرى قيد التشغيل حالياً", "Another cleanup is already running")],
                errors: []
            )
        }
        return result
    }

    private static func performCleanUnlocked(targetIDs: Set<String>, confirmed: [String: [String]]?, dryRun: Bool, l: L10n, modeLabel: String) -> CleanResult {
        let beforeFree = SystemMetrics.collectQuickSnapshot().diskFreeBytes
        // Project folders are looked up again by ID, so one that no longer qualifies is dropped here
        let targets = buildTargets().filter { targetIDs.contains($0.id) }
            + targetIDs.sorted().compactMap(ProjectArtifacts.target(forID:))
        let fm = FileManager.default
        var restoreLines: [String] = []

        var estimatedFreed: UInt64 = 0
        var cleaned: [String] = []
        var skipped: [String] = []
        var errors: [String] = []

        for target in targets {
            // Re-check process table IMMEDIATELY before each target (fail-closed!)
            let freshProcs = SystemMetrics.fetchLiveProcesses()
            if let reason = evaluateGuards(target.guardRules, processes: freshProcs) {
                skipped.append("\(l.targetTitle(target)) (\(reason))")
                continue
            }
            let usage = applyOpenFiles(target, OpenFiles.snapshot())
            if let reason = usage.reason {
                skipped.append("\(l.targetTitle(target)) (\(reason))")
                continue
            }

            // Compute exact per-path stats and refuse if `.git` exists anywhere inside
            var targetPathStats: [(path: String, bytes: UInt64, items: Int, identity: DiskMapScanner.FileIdentity?)] = []
            var totalBytes: UInt64 = 0
            var totalItems = 0
            var hasGit = false
            var hasModels = false
            var hasEnvironment = false
            var isUnreadable = false
            let seen = confirmed.map { Set($0[target.id] ?? []) }

            for path in usage.paths where seen?.contains(path) ?? true {
                let stats = directoryStats(atPath: path)
                if target.id == "app_caches", stats.isProtected { continue }
                if stats.containsGit { hasGit = true }
                if stats.containsModels { hasModels = true }
                if stats.containsEnvironment, target.id != "uv_cache" { hasEnvironment = true }
                if !stats.isComplete { isUnreadable = true }
                if stats.bytes > 0 || stats.items > 0 {
                    targetPathStats.append((path, stats.bytes, stats.items, stats.identity))
                    totalBytes += stats.bytes
                    totalItems += stats.items
                }
            }

            if hasGit {
                skipped.append("\(l.targetTitle(target)) (\(l.t("يحتوي مستودع Git", "contains Git repo")))")
                continue
            }
            if hasModels {
                skipped.append("\(l.targetTitle(target)) (\(l.t("فيه نماذج ذكاء اصطناعي", "contains AI models")))")
                continue
            }
            if hasEnvironment {
                skipped.append("\(l.targetTitle(target)) (\(l.t("فيه بيئة Python", "contains a Python environment")))")
                continue
            }
            if isUnreadable {
                skipped.append("\(l.targetTitle(target)) (\(l.t("تعذّرت قراءة جزء منه", "part of it cannot be read")))")
                continue
            }
            if totalItems == 0 && totalBytes == 0 {
                continue
            }

            // Measuring a large folder takes seconds, and something may have started using it meanwhile
            let recheck = applyOpenFiles(target, OpenFiles.snapshot())
            if let reason = evaluateGuards(target.guardRules, processes: SystemMetrics.fetchLiveProcesses()) ?? recheck.reason {
                skipped.append("\(l.targetTitle(target)) (\(reason))")
                continue
            }
            targetPathStats.removeAll { !recheck.paths.contains($0.path) }

            if dryRun {
                estimatedFreed += totalBytes
                cleaned.append("\(l.targetTitle(target)) (\(SystemMetrics.formatBytes(totalBytes)))")
                continue
            }

            switch target.action {
            case .toolNative(let cmd, let args):
                guard target.paths.allSatisfy({ isStrictlyAllowedPath($0, forTargetID: target.id) }) else {
                    errors.append("\(l.targetTitle(target)): \(l.t("مسار محظور أمنياً", "blocked by safety allowlist"))")
                    continue
                }
                let res = SystemMetrics.runProcess(cmd, args: args, timeoutSeconds: 60.0)
                if res.succeeded {
                    let afterStats = target.paths.reduce(UInt64(0)) { $0 + directoryStats(atPath: $1).bytes }
                    let delta = totalBytes > afterStats ? (totalBytes - afterStats) : 0
                    estimatedFreed += delta
                    cleaned.append("\(l.targetTitle(target)) (\(SystemMetrics.formatBytes(delta)))")
                } else {
                    errors.append("\(l.targetTitle(target)): \(l.t("فشل أمر الأداة", "tool command failed")) (exit \(res.exitCode))")
                }

            case .moveToTrash:
                var movedBytes: UInt64 = 0
                for item in targetPathStats {
                    // Same folder as the one just inspected, not another that took its place
                    guard isStrictlyAllowedPath(item.path, forTargetID: target.id),
                          item.identity != nil, DiskMapScanner.FileIdentity(item.path) == item.identity else {
                        errors.append("\(l.targetTitle(target)): \(l.t("مسار محظور أمنياً", "blocked by safety allowlist"))")
                        continue
                    }
                    do {
                        try fm.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
                        movedBytes += item.bytes
                    } catch {
                        errors.append("\(l.targetTitle(target)): \(error.localizedDescription)")
                    }
                }
                if movedBytes > 0 {
                    estimatedFreed += movedBytes
                    cleaned.append("\(l.targetTitle(target)) (\(SystemMetrics.formatBytes(movedBytes)) → Trash)")
                }

            case .removeDirectoryContentsOrItem:
                var removedBytes: UInt64 = 0
                for item in targetPathStats {
                    // Same folder as the one just inspected, not another that took its place
                    guard isStrictlyAllowedPath(item.path, forTargetID: target.id),
                          item.identity != nil, DiskMapScanner.FileIdentity(item.path) == item.identity else {
                        errors.append("\(l.targetTitle(target)): \(l.t("مسار محظور أمنياً", "blocked by safety allowlist"))")
                        continue
                    }
                    do {
                        try fm.removeItem(atPath: item.path)
                        removedBytes += item.bytes
                    } catch {
                        errors.append("\(l.targetTitle(target)): \(error.localizedDescription)")
                    }
                }
                if removedBytes > 0 {
                    estimatedFreed += removedBytes
                    cleaned.append("\(l.targetTitle(target)) (\(SystemMetrics.formatBytes(removedBytes)))")
                    if let line = target.restoreLine { restoreLines.append(line) }
                }
            }
        }

        let afterFree = SystemMetrics.collectQuickSnapshot().diskFreeBytes
        let actualDelta = Int64(afterFree) - Int64(beforeFree)

        let result = CleanResult(
            estimatedFreedBytes: estimatedFreed,
            actualDiskDeltaBytes: actualDelta,
            cleanedNames: cleaned,
            skippedNames: skipped,
            errors: errors,
            restoreLines: restoreLines
        )
        appendStructuredLog(result: result, mode: dryRun ? "DRY-RUN" : modeLabel)
        return result
    }

    static func runAutoClean(dryRun: Bool = false) -> CleanResult {
        let lang = savedLanguage()
        let l = L10n(lang: lang)

        // Enforce 72-hour gate for "every3days" schedule using persisted last-success timestamp
        if !dryRun && ScheduleManager.currentFrequency() == .every3Days {
            if let lastRun = ScheduleManager.lastAutoCleanSuccessDate(),
               Date().timeIntervalSince(lastRun) < 70 * 3600 {
                return CleanResult(
                    estimatedFreedBytes: 0,
                    actualDiskDeltaBytes: 0,
                    cleanedNames: [],
                    skippedNames: [l.t("لم تمر 72 ساعة منذ آخر تنظيف تلقائي", "Less than 72h since last auto-clean")],
                    errors: []
                )
            }
        }

        let targets = buildTargets().filter { $0.includeInAutoClean }
        let ids = Set(targets.map(\.id))
        let result = clean(targetIDs: ids, dryRun: dryRun, language: lang, modeLabel: "AUTO-CLEAN")

        if !dryRun && !result.hasErrors {
            ScheduleManager.recordAutoCleanSuccess()
        }

        if !dryRun {
            let snap = SystemMetrics.collectQuickSnapshot()
            let freed = result.displayFreedBytes
            if freed >= 50 * 1_048_576 {
                let title = l.t("MacPulse — تنظيف دوري", "MacPulse — Periodic Clean")
                let body = l.t(
                    "تم تحرير \(SystemMetrics.formatBytes(freed)) بأمان — المتاح الآن \(SystemMetrics.formatBytes(snap.diskFreeBytes))",
                    "Safely freed \(SystemMetrics.formatBytes(freed)) — \(SystemMetrics.formatBytes(snap.diskFreeBytes)) free now"
                )
                sendSafeNotification(title: title, body: body)
            } else if snap.isDiskLow {
                let title = l.t("MacPulse — تنبيه المساحة", "MacPulse — Low Disk Space")
                let body = l.t(
                    "المساحة الحرة منخفضة (\(SystemMetrics.formatBytes(snap.diskFreeBytes))). افتح MacPulse للمراجعة.",
                    "Free space is low (\(SystemMetrics.formatBytes(snap.diskFreeBytes))). Open MacPulse to review."
                )
                sendSafeNotification(title: title, body: body)
            }
        }
        return result
    }

    /// Strict per-target path allowlist + symlink rejection via `lstat` + owner check.
    static func isStrictlyAllowedPath(_ path: String, forTargetID targetID: String) -> Bool {
        let home = homeDir
        let standardized = (path as NSString).standardizingPath

        // Hard global bans
        if ModelLibrary.isModelPath(standardized) { return false }
        if standardized.contains("/.t3/") || standardized.contains("/.claude") || standardized.contains("/_npx") {
            return false
        }

        // Verify target itself exists (via lstat so broken symlinks are seen) and is NOT a symlink, and is owned by current user
        var st = stat()
        guard lstat(standardized, &st) == 0 else { return false }
        if (st.st_mode & S_IFMT) == S_IFLNK { return false }
        guard st.st_uid == getuid() else { return false }

        // Check parent components under $HOME for symlinks (prevents symlink redirection attacks)
        if standardized.hasPrefix(home + "/") {
            let rel = String(standardized.dropFirst(home.count + 1))
            var cur = home
            for comp in rel.split(separator: "/") {
                cur += "/\(comp)"
                var pst = stat()
                guard lstat(cur, &pst) == 0 else { return false }
                if (pst.st_mode & S_IFMT) == S_IFLNK { return false }
            }
        }

        // Exact allowlist per target ID
        let userVarBase = darwinUserBaseDir().map { ($0 as NSString).standardizingPath }
        switch targetID {
        case "chrome_clones":
            guard let base = userVarBase else { return false }
            return standardized == "\(base)/X/com.google.Chrome.code_sign_clone"
        case "uv_cache":
            return standardized == "\(home)/.cache/uv"
        case "hyperframes_cache":
            if standardized == "\(home)/.cache/hyperframes" { return true }
            if let base = userVarBase {
                let prefix = "\(base)/T/hyperframes-extract-cache-"
                let name = (standardized as NSString).lastPathComponent
                return standardized == "\(base)/T/\(name)" && standardized.hasPrefix(prefix)
            }
            return false
        case "blender_clang":
            guard let base = userVarBase else { return false }
            return standardized == "\(base)/C/org.blenderfoundation.blender" || standardized == "\(base)/C/clang"
        case "codex_cache":
            return standardized == "\(home)/.codex/cache"
        case "pkg_caches":
            let allowed: Set<String> = [
                "\(home)/Library/Caches/Homebrew",
                "\(home)/Library/Caches/pip",
                "\(home)/Library/Caches/node-gyp",
                "\(home)/.npm/_cacache"
            ]
            return allowed.contains(standardized)
        case "browser_caches":
            return standardized == "\(home)/Library/Caches/com.ardia.browser"
                || standardized == "\(home)/Library/Caches/Google/Chrome"
        case "antigravity_scratch":
            return standardized == "\(home)/.gemini/antigravity/scratch"
        case "xcode_derived":
            return standardized == "\(home)/Library/Developer/Xcode/DerivedData"
        case "playwright_browsers":
            return standardized == "\(home)/Library/Caches/ms-playwright"
        case "app_caches":
            return isAppCachePath(standardized)
        case _ where targetID.hasPrefix(ProjectArtifacts.idPrefix):
            return targetID == ProjectArtifacts.idPrefix + standardized && ProjectArtifacts.target(forPath: standardized) != nil
        default:
            return false
        }
    }

    private static func evaluateGuards(_ rules: [ProcessGuardRule], processes: [LiveProcessInfo]?) -> String? {
        guard !rules.isEmpty else { return nil }
        // FAIL-CLOSED: if process listing failed, block cleanup!
        guard let processes else {
            return "ps_unavailable"
        }
        for rule in rules {
            for proc in processes {
                let base = (proc.comm as NSString).lastPathComponent.lowercased()
                let argsLower = proc.args.lowercased()
                if rule.commExact.contains(where: { $0.lowercased() == base }) {
                    return rule.label
                }
                if rule.argsContains.contains(where: { argsLower.contains($0.lowercased()) }) {
                    return rule.label
                }
            }
        }
        return nil
    }

    struct DirStats: Sendable {
        let bytes: UInt64
        let items: Int
        let containsGit: Bool
        var containsModels = false
        var containsEnvironment = false
        var isComplete = true
        var identity: DiskMapScanner.FileIdentity? = nil

        var isProtected: Bool { containsGit || containsModels || containsEnvironment || !isComplete }
    }

    static func directoryStats(atPath path: String) -> DirStats {
        guard let m = DiskMapScanner.measure(path) else {
            // A symlink is reported as one item so it stays visible, but its target is never measured
            var st = stat()
            let isLink = lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
            return DirStats(bytes: 0, items: isLink ? 1 : 0, containsGit: false)
        }
        // An empty folder has nothing to clean, even though the folder itself takes a block
        return m.items == 0 && !isRegularFile(path)
            ? DirStats(bytes: 0, items: 0, containsGit: false, isComplete: m.isComplete)
            : DirStats(bytes: m.bytes, items: max(1, m.items), containsGit: m.containsGit, containsModels: m.containsModels,
                       containsEnvironment: m.containsEnvironment, isComplete: m.isComplete, identity: m.identity)
    }

    private static func isRegularFile(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    /// A `.git` directory, link or `gitdir:` file marks a repository. An empty `.git` file does not:
    /// `uv` drops one inside its own cache, which used to block that cache from ever being cleaned.
    /// Neither do the package copies Xcode checks out inside DerivedData, which it downloads again.
    /// Anything unreadable counts as a repository.
    static func isRepositoryMarker(_ path: String) -> Bool {
        if path.hasPrefix("\(homeDir)/Library/Developer/Xcode/DerivedData/"), path.contains("/SourcePackages/checkouts/") { return false }
        var st = stat()
        guard lstat(path, &st) == 0 else { return true }
        return !((st.st_mode & S_IFMT) == S_IFREG && st.st_size == 0)
    }

    static var structuredLogPath: String {
        "\(homeDir)/Library/Logs/MacPulse-history.jsonl"
    }

    static func appendStructuredLog(result: CleanResult, mode: String) {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        let rec = CleanLogRecord(
            timestamp: formatter.string(from: Date()),
            mode: mode,
            estimatedFreedBytes: result.estimatedFreedBytes,
            actualDiskDeltaBytes: result.actualDiskDeltaBytes,
            cleaned: result.cleanedNames,
            skipped: result.skippedNames,
            errors: result.errors,
            restore: result.restoreLines.isEmpty ? nil : result.restoreLines
        )
        guard let jsonData = try? JSONEncoder().encode(rec),
              let line = String(data: jsonData, encoding: .utf8) else { return }

        var existingLines: [String] = []
        if let content = try? String(contentsOfFile: structuredLogPath, encoding: .utf8) {
            existingLines = content.split(separator: "\n").map(String.init)
        }
        existingLines.append(line)
        // Cap log file to last 80 records to prevent unbounded growth
        if existingLines.count > 80 {
            existingLines = Array(existingLines.suffix(80))
        }
        let payload = existingLines.joined(separator: "\n") + "\n"
        try? FileManager.default.createDirectory(atPath: (structuredLogPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? payload.write(toFile: structuredLogPath, atomically: true, encoding: .utf8)
    }

    static func readRecentLogRecords(limit: Int = 6) -> [CleanLogRecord] {
        guard let content = try? String(contentsOfFile: structuredLogPath, encoding: .utf8) else {
            return []
        }
        let lines = content.split(separator: "\n").suffix(limit).reversed()
        let decoder = JSONDecoder()
        return lines.compactMap { line in
            guard let data = String(line).data(using: .utf8) else { return nil }
            return try? decoder.decode(CleanLogRecord.self, from: data)
        }
    }

    /// Injection-safe macOS notification passing title & body via `osascript` argv (not string interpolation!)
    static func sendSafeNotification(title: String, body: String) {
        let script = """
        on run argv
            display notification (item 2 of argv) with title (item 1 of argv)
        end run
        """
        _ = SystemMetrics.runProcess("/usr/bin/osascript", args: ["-e", script, "--", title, body], timeoutSeconds: 5.0)
    }

    static func savedLanguage() -> AppLanguage {
        UserDefaults.standard.string(forKey: "macpulse.lang")
            .flatMap(AppLanguage.init(rawValue:)) ?? .ar
    }
}
