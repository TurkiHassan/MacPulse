import AppKit
import Darwin

/// A PID plus its start time. macOS reuses PIDs, so a bare number is never enough to signal safely.
struct ProcessIdentity: Hashable, Sendable {
    let pid: Int32
    let startSec: UInt64
    let startUsec: UInt64
    let uid: uid_t

    static func current(_ pid: Int32) -> ProcessIdentity? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return ProcessIdentity(pid: pid, startSec: info.pbi_start_tvsec, startUsec: info.pbi_start_tvusec, uid: info.pbi_uid)
    }

    var isStillRunning: Bool { Self.current(pid) == self }
}

struct StopResult: Sendable {
    let signalled: Int
    let survivors: [ProcessIdentity]
}

enum AppQuitResult: Sendable {
    case quit
    case stillOpen
    case notRunning
    case protected
}

enum ProcessControl {
    /// Apps that macOS relaunches or that hold the session together.
    private static let protectedBundles: Set<String> = [
        "com.turki.macpulse",
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.loginwindow",
        "com.apple.systemuiserver",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.WindowManager",
        "com.apple.Spotlight"
    ]

    static func isProtectedBundle(_ id: String) -> Bool {
        protectedBundles.contains { $0.caseInsensitiveCompare(id) == .orderedSame }
    }

    /// Sends SIGTERM only. Each process must have the same start time, belong to this user and still pass `verify`.
    /// Processes that ignore the request are reported, never force-killed.
    static func stop(_ targets: [ProcessIdentity], timeout: TimeInterval = 4, verify: (Int32) -> Bool) -> StopResult {
        var signalled: [ProcessIdentity] = []
        for target in targets {
            guard target.pid > 1, target.pid != getpid(), target.uid == getuid(),
                  verify(target.pid), target.isStillRunning else { continue }
            if kill(target.pid, SIGTERM) == 0 { signalled.append(target) }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while signalled.contains(where: \.isStillRunning), Date() < deadline {
            usleep(100_000)
        }
        return StopResult(signalled: signalled.count, survivors: signalled.filter(\.isStillRunning))
    }

    /// Stops one MCP group. The process table is read again first; if that fails nothing is signalled.
    static func stopMCPGroup(_ group: MCPGroupUsage) -> StopResult {
        guard let live = SystemMetrics.fetchLiveProcesses() else {
            return StopResult(signalled: 0, survivors: group.processes)
        }
        let matching = Set(live.filter { SystemMetrics.classifyMCP($0)?.name == group.name }.map(\.pid))
        return stop(group.processes) { matching.contains($0) }
    }

    @MainActor
    private static func runningApps(bundlePath: String) -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.standardizedFileURL.path == bundlePath }
    }

    @MainActor
    static func canQuit(bundlePath: String) -> Bool {
        let apps = runningApps(bundlePath: bundlePath)
        guard !apps.isEmpty else { return false }
        return apps.allSatisfy { app in
            app.activationPolicy != .prohibited && !isProtectedBundle(app.bundleIdentifier ?? "com.apple.finder")
        }
    }

    /// The same request as ⌘Q, so the app can still ask about unsaved work.
    @MainActor
    static func quitApp(bundlePath: String) async -> AppQuitResult {
        let apps = runningApps(bundlePath: bundlePath)
        guard !apps.isEmpty else { return .notRunning }
        guard canQuit(bundlePath: bundlePath) else { return .protected }
        apps.forEach { _ = $0.terminate() }
        for _ in 0..<40 {
            if apps.allSatisfy(\.isTerminated) { return .quit }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return .stillOpen
    }
}
