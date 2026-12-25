import Foundation

struct SimDevice: Identifiable, Sendable {
    let id: String
    let name: String
    let runtime: String
    let state: String
    let bytes: UInt64

    var canErase: Bool { state == "Shutdown" }
}

enum SimEraseResult: Sendable {
    case erased(freedBytes: UInt64)
    case notShutDown
    case failed(String)
}

enum SimulatorService {
    private struct DeviceList: Decodable {
        struct Device: Decodable {
            let name: String
            let udid: String
            let state: String
            let dataPathSize: UInt64?
        }
        let devices: [String: [Device]]
    }

    private struct Runtime: Decodable {
        let sizeBytes: UInt64?
    }

    /// Resolved through `xcode-select -p`, because calling `xcrun` without Xcode opens an install dialog.
    private static func simctlPath() -> String? {
        let res = SystemMetrics.runProcess("/usr/bin/xcode-select", args: ["-p"], timeoutSeconds: 5)
        guard res.succeeded else { return nil }
        let path = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines) + "/usr/bin/simctl"
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    static func parseDevices(_ data: Data) -> [SimDevice] {
        guard let list = try? JSONDecoder().decode(DeviceList.self, from: data) else { return [] }
        return list.devices.flatMap { key, devices in
            devices.compactMap { d -> SimDevice? in
                // `simctl erase` also accepts the word "all"; only a real UDID may ever reach it.
                guard UUID(uuidString: d.udid) != nil else { return nil }
                return SimDevice(id: d.udid, name: d.name, runtime: runtimeName(key), state: d.state, bytes: d.dataPathSize ?? 0)
            }
        }.sorted { ($0.bytes, $1.name) > ($1.bytes, $0.name) }
    }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-26-5" → "iOS 26.5"
    private static func runtimeName(_ key: String) -> String {
        let parts = (key.split(separator: ".").last.map(String.init) ?? key).split(separator: "-")
        guard let os = parts.first else { return key }
        return parts.count > 1 ? "\(os) \(parts.dropFirst().joined(separator: "."))" : String(os)
    }

    static func devices() -> [SimDevice] {
        guard let simctl = simctlPath() else { return [] }
        let res = SystemMetrics.runProcess(simctl, args: ["list", "devices", "-j"], timeoutSeconds: 20)
        return res.succeeded ? parseDevices(Data(res.stdout.utf8)) : []
    }

    /// Installed iOS/watchOS/… images. They live outside the home folder, so only simctl knows their size.
    static func runtimeBytes() -> UInt64 {
        guard let simctl = simctlPath() else { return 0 }
        let res = SystemMetrics.runProcess(simctl, args: ["runtime", "list", "-j"], timeoutSeconds: 20)
        guard res.succeeded,
              let runtimes = try? JSONDecoder().decode([String: Runtime].self, from: Data(res.stdout.utf8)) else { return 0 }
        return runtimes.values.reduce(0) { $0 + ($1.sizeBytes ?? 0) }
    }

    /// Resets one simulator to factory state. Its state is read again first, so one booted meanwhile is left alone.
    static func erase(_ device: SimDevice) -> SimEraseResult {
        guard UUID(uuidString: device.id) != nil, let simctl = simctlPath() else { return .failed("simctl") }
        guard let live = devices().first(where: { $0.id == device.id }) else { return .failed("not found") }
        guard live.canErase else { return .notShutDown }
        let res = SystemMetrics.runProcess(simctl, args: ["erase", device.id], timeoutSeconds: 180)
        guard res.succeeded else { return .failed(res.timedOut ? "timeout" : "exit \(res.exitCode)") }
        let after = devices().first { $0.id == device.id }?.bytes ?? 0
        return .erased(freedBytes: live.bytes > after ? live.bytes - after : 0)
    }
}
