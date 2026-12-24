import Foundation
import ServiceManagement
import Darwin

enum AutoCleanFrequency: String, CaseIterable, Identifiable, Sendable {
    case weekly = "weekly"
    case every3Days = "every3days"
    case daily = "daily"

    var id: String { rawValue }
}

struct ScheduleStatus: Sendable {
    let isLoaded: Bool
    let plistExists: Bool
    let frequency: AutoCleanFrequency
    let lastSuccessDate: Date?
    let installPathValid: Bool
}

enum ScheduleManager {
    static let autoCleanLabel = "com.turki.macpulse.autoclean"
    private static let legacyLoginPlistName = "com.turki.macpulse.menubar.plist"
    private static let lastSuccessKey = "macpulse.autoclean.lastSuccess"
    private static let frequencyKey = "macpulse.autoclean.frequency"

    static var launchAgentsDir: String {
        "\(FileManager.default.homeDirectoryForCurrentUser.path)/Library/LaunchAgents"
    }

    static var autoCleanPlistPath: String {
        "\(launchAgentsDir)/\(autoCleanLabel).plist"
    }

    static var launchdOutputLogPath: String {
        "\(FileManager.default.homeDirectoryForCurrentUser.path)/Library/Logs/MacPulse-launchd.log"
    }

    static var installedAppExecutablePath: String? {
        let candidates = [
            "/Applications/MacPulse.app/Contents/MacOS/MacPulse",
            "\(FileManager.default.homeDirectoryForCurrentUser.path)/Applications/MacPulse.app/Contents/MacOS/MacPulse"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    static func currentFrequency() -> AutoCleanFrequency {
        if let saved = UserDefaults.standard.string(forKey: frequencyKey),
           let freq = AutoCleanFrequency(rawValue: saved) {
            return freq
        }
        return .weekly
    }

    static func lastAutoCleanSuccessDate() -> Date? {
        let ts = UserDefaults.standard.double(forKey: lastSuccessKey)
        return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }

    static func recordAutoCleanSuccess() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastSuccessKey)
    }

    static func inspectScheduleStatus() -> ScheduleStatus {
        let uid = getuid()
        let printRes = SystemMetrics.runProcess("/bin/launchctl", args: ["print", "gui/\(uid)/\(autoCleanLabel)"], timeoutSeconds: 5.0)
        return ScheduleStatus(
            isLoaded: printRes.succeeded,
            plistExists: FileManager.default.fileExists(atPath: autoCleanPlistPath),
            frequency: currentFrequency(),
            lastSuccessDate: lastAutoCleanSuccessDate(),
            installPathValid: installedAppExecutablePath != nil
        )
    }

    /// Uses modern `launchctl bootout` / `bootstrap` and verifies with `launchctl print`.
    static func setAutoClean(enabled: Bool, frequency: AutoCleanFrequency) -> (ok: Bool, error: String?) {
        let fm = FileManager.default
        let uid = getuid()
        let domain = "gui/\(uid)"
        let serviceTarget = "\(domain)/\(autoCleanLabel)"

        try? fm.createDirectory(atPath: launchAgentsDir, withIntermediateDirectories: true)

        // Always bootout any existing job cleanly first
        _ = SystemMetrics.runProcess("/bin/launchctl", args: ["bootout", serviceTarget], timeoutSeconds: 5.0)

        if !enabled {
            if fm.fileExists(atPath: autoCleanPlistPath) {
                do {
                    try fm.removeItem(atPath: autoCleanPlistPath)
                } catch {
                    return (false, error.localizedDescription)
                }
            }
            let check = SystemMetrics.runProcess("/bin/launchctl", args: ["print", serviceTarget], timeoutSeconds: 5.0)
            return (!check.succeeded, check.succeeded ? "Job still registered in launchd" : nil)
        }

        guard let execPath = installedAppExecutablePath else {
            return (false, "MacPulse.app must be installed in /Applications or ~/Applications")
        }

        UserDefaults.standard.set(frequency.rawValue, forKey: frequencyKey)

        // Note: "every3days" runs daily at 3:00 AM and exits early in CleanerEngine unless >=72h passed (sleep/reboot safe!)
        let calendarInterval: [String: Int] = (frequency == .weekly)
            ? ["Weekday": 5, "Hour": 3, "Minute": 0]
            : ["Hour": 3, "Minute": 0]

        let dict: [String: Any] = [
            "Label": autoCleanLabel,
            "ProgramArguments": [execPath, "--auto-clean"],
            "StartCalendarInterval": calendarInterval,
            "StandardOutPath": launchdOutputLogPath,
            "StandardErrorPath": launchdOutputLogPath,
            "ProcessType": "Background",
            "LowPriorityIO": true
        ]

        guard let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) else {
            return (false, "Failed to encode launchd plist")
        }

        do {
            try data.write(to: URL(fileURLWithPath: autoCleanPlistPath), options: .atomic)
            chmod(autoCleanPlistPath, 0o600)
        } catch {
            return (false, error.localizedDescription)
        }

        let boot = SystemMetrics.runProcess("/bin/launchctl", args: ["bootstrap", domain, autoCleanPlistPath], timeoutSeconds: 5.0)
        if !boot.succeeded {
            return (false, "launchctl bootstrap failed (exit \(boot.exitCode))")
        }

        let verify = SystemMetrics.runProcess("/bin/launchctl", args: ["print", serviceTarget], timeoutSeconds: 5.0)
        return (verify.succeeded, verify.succeeded ? nil : "Verification via launchctl print failed")
    }

    // MARK: - Login Item via native SMAppService.mainApp (never kills running process!)

    static func isLoginItemEnabled() -> Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setLoginItem(enabled: Bool) -> (ok: Bool, error: String?) {
        // Clean up any legacy plist without unloading the running process
        let legacyPath = "\(launchAgentsDir)/\(legacyLoginPlistName)"
        if FileManager.default.fileExists(atPath: legacyPath) {
            try? FileManager.default.removeItem(atPath: legacyPath)
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return (true, nil)
        } catch {
            return (false, error.localizedDescription)
        }
    }
}
