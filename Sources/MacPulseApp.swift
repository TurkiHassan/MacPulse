import SwiftUI
import AppKit

struct MacPulseApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        MenuBarExtra {
            ContentView(state: state)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: state.menuBarIconName)
                Text(state.menuBarLabelText)
                    .monospacedDigit()
            }
        }
        .menuBarExtraStyle(.window)
    }
}

enum CleanerCLI {
    static func runAutoClean(dryRun: Bool) -> Int32 {
        let result = CleanerEngine.runAutoClean(dryRun: dryRun)
        let snap = SystemMetrics.collectQuickSnapshot()
        print("MacPulse \(dryRun ? "[DRY-RUN]" : "[AUTO-CLEAN]")")
        print("Estimated Freed: \(SystemMetrics.formatBytes(result.estimatedFreedBytes)) | Actual Disk Delta: \(result.actualDiskDeltaBytes / 1_048_576) MB")
        print("Disk Free Now: \(SystemMetrics.formatBytes(snap.diskFreeBytes))")
        if !result.cleanedNames.isEmpty {
            print("Cleaned: \(result.cleanedNames.joined(separator: ", "))")
        }
        if !result.skippedNames.isEmpty {
            print("Skipped: \(result.skippedNames.joined(separator: ", "))")
        }
        if !result.errors.isEmpty {
            print("Errors: \(result.errors.joined(separator: "; "))")
            return 1
        }
        return 0
    }

    static func printStatus() -> Int32 {
        let snap = SystemMetrics.collectQuickSnapshot()
        let audit = SystemMetrics.collectProcessAudit()
        let l = L10n(lang: CleanerEngine.savedLanguage())
        print("Disk Free: \(SystemMetrics.formatBytes(snap.diskFreeBytes)) (\(Int(snap.diskUsedPercent * 100))% used)")
        print("RAM Used: \(String(format: "%.1f / %.0f GB", snap.ramUsedGB, snap.ramTotalGB)) | Compressed: \(String(format: "%.1f GB", snap.compressedGB)) | Swap: \(String(format: "%.2f GB", snap.swapUsedGB)) | Pressure: \(l.pressure(snap.pressureLevel))")
        print("MCP Total: \(SystemMetrics.formatMB(audit.totalMCPMemoryMB)) across \(audit.totalMCPServerCount) logical servers (\(audit.totalMCPProcessCount) procs)")
        for g in audit.mcpGroups {
            print("  - \(g.name): \(SystemMetrics.formatMB(g.memoryMB)) (x\(g.serverCount), hosts: \(g.clients.joined(separator: ", ")))")
        }
        return 0
    }
}
