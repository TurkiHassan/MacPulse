import Foundation
import Darwin

struct SystemSnapshot: Sendable {
    let timestamp: Date
    let totalRAMBytes: UInt64
    let usedRAMBytes: UInt64
    let appRAMBytes: UInt64
    let wiredRAMBytes: UInt64
    let compressedRAMBytes: UInt64
    let swapUsedBytes: UInt64
    let swapTotalBytes: UInt64
    let swapDeltaMB: Double
    let pressureLevel: MemoryPressureLevel
    let diskTotalBytes: UInt64
    let diskFreeBytes: UInt64
    let diskUsedPercent: Double
    let uptimeSeconds: TimeInterval

    var ramUsedPercent: Double {
        guard totalRAMBytes > 0 else { return 0 }
        return min(1.0, Double(usedRAMBytes) / Double(totalRAMBytes))
    }

    var diskFreeGB: Double {
        Double(diskFreeBytes) / 1_073_741_824.0
    }

    var ramUsedGB: Double {
        Double(usedRAMBytes) / 1_073_741_824.0
    }

    var ramTotalGB: Double {
        Double(totalRAMBytes) / 1_073_741_824.0
    }

    var swapUsedGB: Double {
        Double(swapUsedBytes) / 1_073_741_824.0
    }

    var compressedGB: Double {
        Double(compressedRAMBytes) / 1_073_741_824.0
    }

    var isDiskLow: Bool {
        diskFreeGB < 20.0
    }

    /// Avoids permanent warning on static swap: triggers on kernel pressure OR active swap growth (>= 250 MB)
    var isMemoryStressed: Bool {
        pressureLevel != .normal || swapDeltaMB >= 250.0
    }
}

enum MemoryPressureLevel: Int, Sendable {
    case normal = 1
    case warning = 2
    case critical = 4
}

struct MCPGroupUsage: Identifiable, Sendable {
    let id: String
    let name: String
    let serverCount: Int
    let processCount: Int
    let memoryMB: Double
    let clients: [String]
    let processes: [ProcessIdentity]
    /// What each process runs, for the confirmation. Arguments are left out because they can hold keys.
    var commands: [String] = []
}

struct AppMemoryUsage: Identifiable, Sendable {
    let id: String
    let name: String
    let processCount: Int
    let memoryMB: Double
    /// Nil for command-line tools and system services, which cannot be asked to quit.
    let bundlePath: String?
}

struct ProcessAuditSnapshot: Sendable {
    let mcpGroups: [MCPGroupUsage]
    let totalMCPMemoryMB: Double
    let totalMCPServerCount: Int
    let totalMCPProcessCount: Int
    let topApps: [AppMemoryUsage]

    /// Triggers on actual logical server bloat (>= 6 servers or >= 700 MB), not wrapper count
    var isMCPBloated: Bool {
        totalMCPMemoryMB >= 700.0 || totalMCPServerCount >= 6
    }
}

struct ProcessRunResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let timedOut: Bool

    var succeeded: Bool {
        !timedOut && exitCode == 0
    }
}

struct LiveProcessInfo: Sendable {
    let pid: Int32
    let ppid: Int32
    let rssKB: Double
    let comm: String
    let args: String
}

enum SystemMetrics {
    static func collectQuickSnapshot(previousSwapBytes: UInt64? = nil) -> SystemSnapshot {
        let totalRAM = ProcessInfo.processInfo.physicalMemory

        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let hostPort = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, hostPort) }

        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(hostPort, HOST_VM_INFO64, intPtr, &count)
            }
        }

        // Thread-safe POSIX getpagesize() — passes Swift 6 strict concurrency
        let pageSize = UInt64(max(4096, Int(getpagesize())))
        var appBytes: UInt64 = 0
        var wiredBytes: UInt64 = 0
        var compressedBytes: UInt64 = 0
        if kr == KERN_SUCCESS {
            let internalPages = UInt64(vmStats.internal_page_count)
            let purgeablePages = UInt64(vmStats.purgeable_count)
            appBytes = (internalPages > purgeablePages ? (internalPages - purgeablePages) : 0) * pageSize
            wiredBytes = UInt64(vmStats.wire_count) * pageSize
            compressedBytes = UInt64(vmStats.compressor_page_count) * pageSize
        }
        let usedBytes = appBytes + wiredBytes + compressedBytes

        // Swap usage
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        var swapUsed: UInt64 = 0
        var swapTotal: UInt64 = 0
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            swapUsed = swap.xsu_used
            swapTotal = swap.xsu_total
        }

        let swapDeltaMB: Double
        if let prev = previousSwapBytes, swapUsed > prev {
            swapDeltaMB = Double(swapUsed - prev) / 1_048_576.0
        } else {
            swapDeltaMB = 0
        }

        // Kernel memory pressure level
        var pressureRaw: Int32 = 1
        var pressureSize = MemoryLayout<Int32>.size
        let pressure: MemoryPressureLevel
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &pressureRaw, &pressureSize, nil, 0) == 0,
           let parsed = MemoryPressureLevel(rawValue: Int(pressureRaw)) {
            pressure = parsed
        } else {
            pressure = .normal
        }

        // Disk capacity (real unallocated free space, matching df)
        var diskTotal: UInt64 = 0
        var diskFree: UInt64 = 0
        let dataURL = URL(fileURLWithPath: "/System/Volumes/Data")
        let targetURL = FileManager.default.fileExists(atPath: dataURL.path) ? dataURL : URL(fileURLWithPath: "/")
        if let values = try? targetURL.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]) {
            diskTotal = UInt64(values.volumeTotalCapacity ?? 0)
            diskFree = UInt64(values.volumeAvailableCapacity ?? 0)
        }
        let diskUsedPct = diskTotal > 0 ? max(0, min(1.0, Double(diskTotal - diskFree) / Double(diskTotal))) : 0

        return SystemSnapshot(
            timestamp: Date(),
            totalRAMBytes: totalRAM,
            usedRAMBytes: usedBytes,
            appRAMBytes: appBytes,
            wiredRAMBytes: wiredBytes,
            compressedRAMBytes: compressedBytes,
            swapUsedBytes: swapUsed,
            swapTotalBytes: swapTotal,
            swapDeltaMB: swapDeltaMB,
            pressureLevel: pressure,
            diskTotalBytes: diskTotal,
            diskFreeBytes: diskFree,
            diskUsedPercent: diskUsedPct,
            uptimeSeconds: ProcessInfo.processInfo.systemUptime
        )
    }

    /// Fast, accurate physical footprint per PID via native `proc_pid_rusage` (no `top` subprocess!).
    static func physicalFootprintMB(pid: Int32) -> Double? {
        var rinfo = rusage_info_v4()
        let kr = withUnsafeMutablePointer(to: &rinfo) { ptr -> Int32 in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rPtr in
                proc_pid_rusage(pid, RUSAGE_INFO_V4, rPtr)
            }
        }
        guard kr == 0 else { return nil }
        return Double(rinfo.ri_phys_footprint) / 1_048_576.0
    }

    /// Reads process table cleanly; returns nil if `ps` fails or times out (fail-closed for safety guards!)
    static func fetchLiveProcesses() -> [LiveProcessInfo]? {
        let res = runProcess("/bin/ps", args: ["-axo", "pid=,ppid=,rss=,comm=,args="], timeoutSeconds: 5.0)
        guard res.succeeded else { return nil }
        var list: [LiveProcessInfo] = []
        for line in res.stdout.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(maxSplits: 4, whereSeparator: { $0.isWhitespace })
            guard parts.count >= 4,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1]),
                  let rssKB = Double(parts[2]) else { continue }
            let comm = String(parts[3])
            let args = parts.count == 5 ? String(parts[4]) : comm
            list.append(LiveProcessInfo(pid: pid, ppid: ppid, rssKB: rssKB, comm: comm, args: args))
        }
        return list.isEmpty ? nil : list
    }

    static func collectProcessAudit() -> ProcessAuditSnapshot {
        guard let procs = fetchLiveProcesses() else {
            return ProcessAuditSnapshot(mcpGroups: [], totalMCPMemoryMB: 0, totalMCPServerCount: 0, totalMCPProcessCount: 0, topApps: [])
        }

        let selfPID = getpid()
        var byPID: [Int32: LiveProcessInfo] = [:]
        byPID.reserveCapacity(procs.count)
        for p in procs { byPID[p.pid] = p }

        // Classify MCP processes and deduplicate wrapper+child into logical server instances
        var mcpByPID: [Int32: String] = [:]
        var mcpCommands: [Int32: String] = [:]
        for p in procs {
            if p.pid == selfPID { continue }
            if let match = classifyMCP(p) {
                mcpByPID[p.pid] = match.name
                mcpCommands[p.pid] = match.command
            }
        }

        struct MCPAgg {
            var serverCount = 0
            var processCount = 0
            var memoryMB = 0.0
            var clients: Set<String> = []
            var processes: [ProcessIdentity] = []
            var commands: [String] = []
        }

        var mcpBuckets: [String: MCPAgg] = [:]
        // Keyed by location: two copies of an app share a name, and quitting one must not claim both
        var appBuckets: [String: (name: String, count: Int, mb: Double, bundlePath: String?)] = [:]

        for p in procs {
            if p.pid == selfPID { continue }
            let mb = physicalFootprintMB(pid: p.pid) ?? (p.rssKB / 1024.0)

            if let mcpName = mcpByPID[p.pid] {
                var agg = mcpBuckets[mcpName] ?? MCPAgg()
                agg.processCount += 1
                agg.memoryMB += mb
                // Count as a logical server root only if its parent is NOT the same MCP type
                let parentIsSameMCP = mcpByPID[p.ppid] == mcpName
                if !parentIsSameMCP {
                    agg.serverCount += 1
                }
                agg.clients.insert(resolveOwningClient(pid: p.pid, byPID: byPID))
                if let identity = ProcessIdentity.current(p.pid) {
                    agg.processes.append(identity)
                    agg.commands.append(mcpCommands[p.pid] ?? mcpName)
                }
                mcpBuckets[mcpName] = agg
                continue // listed as an MCP server, so not counted again under an app
            }

            if let app = classifyApp(pid: p.pid, comm: p.comm, args: p.args) {
                let key = app.bundlePath ?? app.name
                let prev = appBuckets[key] ?? (app.name, 0, 0, app.bundlePath)
                appBuckets[key] = (app.name, prev.count + 1, prev.mb + mb, app.bundlePath)
            }
        }

        let mcpGroups = mcpBuckets.map { key, agg in
            MCPGroupUsage(
                id: key,
                name: key,
                serverCount: max(1, agg.serverCount),
                processCount: agg.processCount,
                memoryMB: agg.memoryMB,
                clients: agg.clients.sorted(),
                processes: agg.processes,
                commands: agg.commands
            )
        }.sorted { $0.memoryMB > $1.memoryMB }

        let totalMCPMB = mcpGroups.reduce(0) { $0 + $1.memoryMB }
        let totalMCPServers = mcpGroups.reduce(0) { $0 + $1.serverCount }
        let totalMCPProcs = mcpGroups.reduce(0) { $0 + $1.processCount }

        let topApps = appBuckets
            .map { AppMemoryUsage(id: $0.key, name: $0.value.name, processCount: $0.value.count, memoryMB: $0.value.mb, bundlePath: $0.value.bundlePath) }
            .sorted { $0.memoryMB > $1.memoryMB }
            .prefix(10)

        return ProcessAuditSnapshot(
            mcpGroups: mcpGroups,
            totalMCPMemoryMB: totalMCPMB,
            totalMCPServerCount: totalMCPServers,
            totalMCPProcessCount: totalMCPProcs,
            topApps: Array(topApps)
        )
    }

    private static func resolveOwningClient(pid: Int32, byPID: [Int32: LiveProcessInfo]) -> String {
        var cur = pid
        for _ in 0..<8 {
            guard let info = byPID[cur] else { break }
            let lower = info.args.lowercased()
            if lower.contains("claude-code-fixed") { return "Claude Desktop (Code)" }
            if lower.contains("/applications/claude.app/") { return "Claude Desktop" }
            if lower.contains("/.local/bin/agy") { return "Antigravity" }
            if lower.contains("/applications/t3 code") { return "T3 Code" }
            if lower.contains("codex") && !lower.contains("mcp") { return "Codex" }
            if (info.comm as NSString).lastPathComponent.lowercased() == "claude" { return "Claude CLI" }
            if info.ppid <= 1 || info.ppid == cur { break }
            cur = info.ppid
        }
        return "Other"
    }

    /// Server name → text that identifies it in a command line.
    private static let mcpMarkers: [(name: String, marker: String)] = [
        ("rea-agents", "rea-agents"), ("rea-agents", "/.bin/rea mcp"),
        ("playwright-mcp", "@playwright/mcp"), ("playwright-mcp", "/playwright-mcp"),
        ("chrome-devtools-mcp", "chrome-devtools-mcp"),
        ("telegram-mcp", "mcp-telegram-local"),
        ("pdf-viewer", "mcp-pdf-server"), ("pdf-viewer", "@modelcontextprotocol/server-pdf"),
        ("XcodeBuildMCP", "xcodebuildmcp"),
        ("blender-mcp", "blender-mcp"), ("blender-mcp", "mcp-for-blender"),
        ("effectcraft", "effectcraft-cli mcp"),
        ("audio-analyzer", "audio-analyzer-mcp"),
        ("autoflow", "autoflow-agent"),
        ("computer-use", "skycomputeruseclient")
    ]

    /// The part of a command line that names what is being run, or nil when that is not clear.
    /// Text after it is only an argument: `pytest tests/blender-mcp` runs pytest.
    private static func entryPoint(executable: String, args: String) -> String? {
        let base = (executable as NSString).lastPathComponent.lowercased()
        guard ["node", "npm", "npx", "bun", "bunx", "deno", "uv", "uvx", "ruby", "java"].contains(base) || base.hasPrefix("python") else { return nil }

        // npm replaces its own title, so the executable says `node` while the text says `npm exec …`
        var words = args.split(separator: " ").map(String.init)
        let launcher = (words.first.map { ($0 as NSString).lastPathComponent }) ?? ""
        if ["npm", "npx", "uv", "uvx", "bunx"].contains(launcher) {
            words.removeFirst()
            var folder: String?
            while let word = words.first {
                words.removeFirst()
                if ["--from", "--package", "-p"].contains(word) { return words.first }
                if ["--directory", "--project"].contains(word) { folder = words.first; words = Array(words.dropFirst()); continue }
                if ["--with", "--python"].contains(word) { words = Array(words.dropFirst()); continue }
                if word.hasPrefix("-") || ["exec", "run", "tool", "uvx", "x"].contains(word) { continue }
                // `uv --directory /path/to/server run main.py`
                if let folder, word.hasSuffix(".py") || word.contains("mcp") || word.contains("server") { return "\(folder)/\(word)" }
                return word
            }
            return nil
        }

        guard let program = args.range(of: #"^.*?(python[0-9.]*|node|bun|deno|ruby|java)\s+(-\S+\s+)*"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let rest = args[program.upperBound...]
        guard rest.hasPrefix("/") else { return rest.split(separator: " ").first.map(String.init) }
        // A path can hold spaces, but a new path, an option or anything after a script file starts the next argument
        let end = rest.range(of: #"\s+[-/]|(?<=\.(py|js|ts|rb))\s|(?<=\.(mjs|cjs|jar))\s"#, options: .regularExpression)?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }

    /// A process counts as a server only if it runs the server: its own executable carries the name, or a runtime
    /// starts it. An editor, `tail` or a test run that merely mentions the name does not.
    static func classifyMCP(executable: String, args: String) -> (name: String, command: String)? {
        let lower = args.lowercased()
        let program = (executable as NSString).lastPathComponent
        guard let match = mcpMarkers.first(where: { lower.contains($0.marker) }) else { return nil }
        let words = match.marker.split(separator: " ")
        if program.lowercased().contains(words[0]) { return (match.name, program) }
        guard let entry = entryPoint(executable: executable, args: args)?.trimmingCharacters(in: .whitespaces),
              "/\(entry.lowercased())".contains(words[0]) else { return nil }
        return (match.name, "\(program) \(entry.split(separator: "/").suffix(2).joined(separator: "/"))")
    }

    static func classifyMCP(_ process: LiveProcessInfo) -> (name: String, command: String)? {
        let lower = process.args.lowercased()
        guard mcpMarkers.contains(where: { lower.contains($0.marker) }), let path = executablePath(process.pid) else { return nil }
        return classifyMCP(executable: path, args: commandLine(comm: process.comm, args: process.args))
    }

    /// npm names its process "npm exec @playwr…". The spaces push the end of that name into the arguments:
    /// "exec @playwr npm exec @playwright/mcp@latest".
    static func commandLine(comm: String, args: String) -> String {
        guard ["npm", "npx"].contains(comm), !args.hasPrefix(comm), let start = args.range(of: " \(comm) ") else { return args }
        return comm + " " + args[start.upperBound...]
    }

    /// The real executable. `ps` shortens it, and a process can rewrite its own title.
    static func executablePath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
    }

    /// The outermost `.app` that contains an executable, so helpers count toward their app.
    static func appBundle(inExecutablePath path: String) -> (name: String, path: String)? {
        guard let end = path.range(of: ".app/") else { return nil }
        let bundle = String(path[..<end.lowerBound]) + ".app"
        return (((bundle as NSString).lastPathComponent as NSString).deletingPathExtension, bundle)
    }

    private static func classifyApp(pid: Int32, comm: String, args: String) -> (name: String, bundlePath: String?)? {
        // Arguments can merely mention another app
        let path = executablePath(pid) ?? args
        let lower = path.lowercased()
        if lower.contains("/coresimulator/volumes/") || lower.contains("coresimulator.framework") || lower.contains("simulator.app") {
            return ("iOS Simulator", nil)
        }
        // The CLI ships inside a small bundle of its own, but it is not an app anyone can quit
        if !path.hasPrefix("/Applications/"), (path as NSString).lastPathComponent.lowercased() == "claude" { return ("Claude CLI", nil) }
        if let app = appBundle(inExecutablePath: path) { return (app.name, app.path) }
        if lower.contains("windowserver") { return ("WindowServer", nil) }
        if args.lowercased().contains("/.local/bin/agy") { return ("Antigravity (agy)", nil) }
        if args.lowercased().contains("claude-code-fixed") || (comm as NSString).lastPathComponent.lowercased() == "claude" { return ("Claude CLI", nil) }
        return nil
    }

    /// Runs a subprocess with a strict timeout and returns structured status + output.
    static func runProcess(_ launchPath: String, args: [String], timeoutSeconds: TimeInterval = 15.0) -> ProcessRunResult {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: launchPath)
        task.arguments = args
        // Apps start without a locale, and then `lsof` and `ps` escape every non-ASCII letter in a path
        task.environment = ProcessInfo.processInfo.environment.merging(["LC_ALL": "en_US.UTF-8"]) { $1 }
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice

        // Not `waitUntilExit()`: off the main thread it can miss the exit of a short-lived process and wait forever
        let finished = DispatchGroup()
        finished.enter()
        task.terminationHandler = { _ in finished.leave() }
        do {
            try task.run()
        } catch {
            return ProcessRunResult(exitCode: -1, stdout: "", timedOut: false)
        }

        final class DataBox: @unchecked Sendable { var data = Data() }
        let box = DataBox()
        DispatchQueue.global(qos: .utility).async(group: finished) {
            box.data = pipe.fileHandleForReading.readDataToEndOfFile()
        }

        if finished.wait(timeout: .now() + timeoutSeconds) == .timedOut {
            if task.isRunning {
                task.terminate()
            }
            return ProcessRunResult(exitCode: -1, stdout: "", timedOut: true)
        }

        let out = String(data: box.data, encoding: .utf8) ?? ""
        return ProcessRunResult(exitCode: task.terminationStatus, stdout: out, timedOut: false)
    }

    static func formatBytes(_ bytes: UInt64) -> String {
        let gb = Double(bytes) / 1_073_741_824.0
        if gb >= 1.0 {
            return String(format: "%.1f GB", gb)
        }
        let mb = Double(bytes) / 1_048_576.0
        if mb >= 1.0 {
            return String(format: "%.0f MB", mb)
        }
        let kb = Double(bytes) / 1024.0
        return String(format: "%.0f KB", kb)
    }

    static func formatMB(_ mb: Double) -> String {
        if mb >= 1024.0 {
            return String(format: "%.2f GB", mb / 1024.0)
        }
        return String(format: "%.0f MB", mb)
    }
}
