import Foundation
import SwiftUI
import AppKit

enum BannerKind: Sendable {
    case success
    case warning
    case error
}

struct StatusBanner: Sendable {
    let kind: BannerKind
    let message: String
}

/// Everything that changes the Mac goes through one of these and waits for an explicit confirmation.
enum PendingAction: Sendable {
    case clean
    case stopMCP(MCPGroupUsage)
    case quitApp(AppMemoryUsage)
    case eraseSimulator(SimDevice)
}

struct UsagePoint: Sendable {
    let date: Date
    let ramPercent: Double
    let swapBytes: UInt64
}

/// One row of "who is using memory": an app or an MCP server group.
struct MemoryConsumer: Identifiable {
    enum Kind {
        case app(AppMemoryUsage)
        case mcp(MCPGroupUsage)
    }

    let kind: Kind
    let canStop: Bool

    var id: String {
        switch kind {
        case .app(let app): return "app.\(app.id)"
        case .mcp(let group): return "mcp.\(group.id)"
        }
    }

    var name: String {
        switch kind {
        case .app(let app): return app.name
        case .mcp(let group): return group.name
        }
    }

    var memoryMB: Double {
        switch kind {
        case .app(let app): return app.memoryMB
        case .mcp(let group): return group.memoryMB
        }
    }
}

struct Verdict {
    enum Level { case good, warning, critical }
    let level: Level
    let title: String
    let detail: String
}

@MainActor
final class AppState: ObservableObject {
    @Published var language: AppLanguage
    @Published var snapshot: SystemSnapshot
    @Published var processAudit: ProcessAuditSnapshot?
    @Published var targets: [CleanupTarget] = []
    @Published var selectedTargetIDs: Set<String> = []
    @Published var isScanningProcesses = false
    @Published var isScanningDisk = false
    @Published var isCleaning = false
    @Published var pendingAction: PendingAction?
    @Published var busyIDs: Set<String> = []
    @Published var statusBanner: StatusBanner? {
        didSet { scheduleBannerDismissal() }
    }
    @Published var consumers: [MemoryConsumer] = []
    @Published var history: [UsagePoint] = []
    @Published var diskMap: DiskMap?
    @Published var diskScanProgress: Double?
    @Published var simulators: [SimDevice] = []
    /// Shown for information only. See `ModelLibrary`.
    @Published var models: [ModelFolder] = []
    @Published var scheduleStatus: ScheduleStatus
    @Published var autoCleanEnabled: Bool
    @Published var frequency: AutoCleanFrequency
    @Published var launchAtLogin: Bool
    @Published var recentLogs: [CleanLogRecord] = []

    // Cloud AI Risk Advisor state (lazy-loaded Keychain — no prompt at launch!)
    @Published var aiProvider: AIProvider
    @Published var aiModel: String
    @Published var aiBaseURL: String
    @Published var aiAPIKey: String = ""
    @Published var hasLoadedAIKey = false
    @Published var chatMessages: [ChatMessage] = []
    @Published var chatInput: String = ""
    @Published var isAskingAI = false
    @Published var isTestingAI = false
    @Published var aiError: String?
    @Published var showAISettings = false

    private var timer: Timer?
    private var bannerTask: Task<Void, Never>?
    private var diskScanTask: Task<Void, Never>?
    private var lastDiskScanDate: Date?
    private var hasInitializedSelection = false
    private var scanGeneration: UInt64 = 0
    private var activeAITask: Task<Void, Never>?

    var l10n: L10n { L10n(lang: language) }

    init() {
        let savedLang = CleanerEngine.savedLanguage()
        self.language = savedLang
        let initialSnap = SystemMetrics.collectQuickSnapshot()
        self.snapshot = initialSnap
        self.history = [UsagePoint(date: initialSnap.timestamp, ramPercent: initialSnap.ramUsedPercent, swapBytes: initialSnap.swapUsedBytes)]
        self.diskMap = DiskMapScanner.loadCached()

        let sched = ScheduleManager.inspectScheduleStatus()
        self.scheduleStatus = sched
        self.autoCleanEnabled = sched.isLoaded
        self.frequency = sched.frequency
        self.launchAtLogin = ScheduleManager.isLoginItemEnabled()
        self.recentLogs = CleanerEngine.readRecentLogRecords()

        let savedProvider = UserDefaults.standard.string(forKey: "macpulse.ai.provider")
            .flatMap(AIProvider.init(rawValue:)) ?? .gemini
        self.aiProvider = savedProvider
        self.aiModel = Self.migratedModelID(for: savedProvider)
        self.aiBaseURL = UserDefaults.standard.string(forKey: "macpulse.ai.url.\(savedProvider.rawValue)") ?? ""

        // Mach/sysctl calls only, no subprocesses: cheap enough to draw the last 20 minutes
        timer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshQuickMetrics()
            }
        }
        timer?.tolerance = 5
    }

    private static func migratedModelID(for provider: AIProvider) -> String {
        let key = "macpulse.ai.model.\(provider.rawValue)"
        guard let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty else {
            return provider.defaultModel
        }
        // Automatically migrate retired defaults to current Dec 2026 models
        let retired: Set<String> = ["gemini-2.5-flash", "claude-haiku-4-5-20251001", "gpt-4o-mini"]
        if retired.contains(saved) {
            UserDefaults.standard.set(provider.defaultModel, forKey: key)
            return provider.defaultModel
        }
        return saved
    }

    func ensureAIKeyLoaded() {
        guard !hasLoadedAIKey else { return }
        aiAPIKey = KeychainStore.load(account: aiProvider.rawValue)
        hasLoadedAIKey = true
        if aiAPIKey.isEmpty {
            showAISettings = true
        }
    }

    func toggleLanguage() {
        language = (language == .ar) ? .en : .ar
        UserDefaults.standard.set(language.rawValue, forKey: "macpulse.lang")
    }

    func selectAIProvider(_ provider: AIProvider) {
        activeAITask?.cancel()
        activeAITask = nil
        isAskingAI = false
        // Isolate chats per provider so history is never sent to a different provider
        chatMessages.removeAll()
        aiError = nil

        aiProvider = provider
        UserDefaults.standard.set(provider.rawValue, forKey: "macpulse.ai.provider")
        aiModel = Self.migratedModelID(for: provider)
        aiBaseURL = UserDefaults.standard.string(forKey: "macpulse.ai.url.\(provider.rawValue)") ?? ""
        aiAPIKey = KeychainStore.load(account: provider.rawValue)
        hasLoadedAIKey = true
        if aiAPIKey.isEmpty {
            showAISettings = true
        }
    }

    func saveAISettings() {
        if !aiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                _ = try AIAdvisorService.validateEndpointURL(aiBaseURL, fallback: aiProvider.defaultBaseURL)
            } catch {
                aiError = error.localizedDescription
                return
            }
        }

        let saveResult = KeychainStore.save(key: aiAPIKey, account: aiProvider.rawValue)
        guard saveResult.ok else {
            aiError = saveResult.error ?? l10n.t("فشل حفظ المفتاح في Keychain", "Failed to save key in Keychain")
            return
        }
        UserDefaults.standard.set(aiModel, forKey: "macpulse.ai.model.\(aiProvider.rawValue)")
        UserDefaults.standard.set(aiBaseURL, forKey: "macpulse.ai.url.\(aiProvider.rawValue)")
        showAISettings = false
        aiError = nil
        statusBanner = StatusBanner(kind: .success, message: l10n.t("تم حفظ مفتاح الـ API بأمان في Keychain", "API key saved securely in Keychain"))
    }

    func testAIConnection() {
        guard !isTestingAI else { return }
        isTestingAI = true
        aiError = nil
        let provider = aiProvider
        let key = aiAPIKey
        let model = aiModel
        let url = aiBaseURL
        let l = l10n

        Task {
            do {
                _ = try await AIAdvisorService.send(
                    provider: provider,
                    apiKey: key,
                    model: model,
                    customBaseURL: url,
                    systemPrompt: "Reply with OK.",
                    history: [],
                    userMessage: "ping"
                )
                self.isTestingAI = false
                self.statusBanner = StatusBanner(kind: .success, message: l.t("الاتصال بالنموذج ناجح!", "Connection succeeded!"))
            } catch {
                self.isTestingAI = false
                self.aiError = error.localizedDescription
            }
        }
    }

    var hasAIKey: Bool {
        !aiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var menuBarLabelText: String {
        String(format: "%.0f GB", snapshot.diskFreeGB)
    }

    var menuBarIconName: String {
        if snapshot.isDiskLow || snapshot.pressureLevel == .critical {
            return "exclamationmark.triangle.fill"
        }
        if snapshot.isMemoryStressed {
            return "memorychip.fill"
        }
        return "internaldrive.fill"
    }

    /// Eligible selected targets ONLY (excludes blocked or empty targets!)
    var eligibleSelectedTargets: [CleanupTarget] {
        targets.filter { selectedTargetIDs.contains($0.id) && !$0.isBlocked && $0.isNonEmpty }
    }

    var totalSelectedBytes: UInt64 {
        eligibleSelectedTargets.reduce(0) { $0 + $1.sizeBytes }
    }

    func refreshQuickMetrics() {
        // Swap growth is judged over the last minute, however often the popover is opened
        let minuteAgo = Date().addingTimeInterval(-65)
        let reference = history.first { $0.date >= minuteAgo } ?? history.last
        record(SystemMetrics.collectQuickSnapshot(previousSwapBytes: reference?.swapBytes))
    }

    private func record(_ snap: SystemSnapshot) {
        snapshot = snap
        let start = snap.timestamp.addingTimeInterval(-20 * 60)
        history = history.filter { $0.date >= start }
            + [UsagePoint(date: snap.timestamp, ramPercent: snap.ramUsedPercent, swapBytes: snap.swapUsedBytes)]
    }

    var verdict: Verdict {
        let l = l10n
        let top = consumers.first.map {
            l.t("أكبر مستهلك: \($0.name)، \(l.mb($0.memoryMB))", "Largest consumer: \($0.name), \(l.mb($0.memoryMB))")
        }
        if snapshot.pressureLevel == .critical {
            return Verdict(level: .critical, title: l.t("الذاكرة ممتلئة", "Memory is full"), detail: top ?? "")
        }
        if snapshot.isDiskLow {
            return Verdict(
                level: snapshot.diskFreeGB < 8 ? .critical : .warning,
                title: l.t("القرص يوشك أن يمتلئ", "Disk is almost full"),
                detail: l.t("بقي \(l.bytes(snapshot.diskFreeBytes)) فقط", "Only \(l.bytes(snapshot.diskFreeBytes)) left")
            )
        }
        if snapshot.isMemoryStressed {
            return Verdict(level: .warning, title: l.t("الذاكرة تحت الضغط", "Memory is under pressure"), detail: top ?? "")
        }
        if let audit = processAudit, audit.isMCPBloated {
            return Verdict(
                level: .warning,
                title: l.t("سيرفرات MCP كثيرة", "Many MCP servers running"),
                detail: "\(l.servers(audit.totalMCPServerCount, of: "MCP")) · \(l.mb(audit.totalMCPMemoryMB))"
            )
        }
        return Verdict(
            level: .good,
            title: l.t("جهازك مرتاح", "Your Mac is fine"),
            detail: l.t("لا ضغط على الذاكرة، والقرص فيه متسع", "No memory pressure, and the disk has room")
        )
    }

    private func scheduleBannerDismissal() {
        bannerTask?.cancel()
        guard statusBanner?.kind == .success else { return }
        bannerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            self?.statusBanner = nil
        }
    }

    private func apply(_ audit: ProcessAuditSnapshot) {
        processAudit = audit
        consumers = (audit.topApps.map { app in
            MemoryConsumer(kind: .app(app), canStop: app.bundlePath.map(ProcessControl.canQuit(bundlePath:)) ?? false)
        } + audit.mcpGroups.map { MemoryConsumer(kind: .mcp($0), canStop: !$0.processes.isEmpty) })
            .sorted { $0.memoryMB > $1.memoryMB }
    }

    // MARK: - Confirmed actions

    func confirmPendingAction() {
        guard let action = pendingAction else { return }
        pendingAction = nil
        switch action {
        case .clean: runConfirmedCleanup()
        case .stopMCP(let group): stopMCP(group)
        case .quitApp(let app): quitApp(app)
        case .eraseSimulator(let device): eraseSimulator(device)
        }
    }

    private func stopMCP(_ group: MCPGroupUsage) {
        let id = "mcp.\(group.id)"
        guard busyIDs.insert(id).inserted else { return }
        Task.detached(priority: .userInitiated) {
            let result = ProcessControl.stopMCPGroup(group)
            // Clients often start a fresh copy at once, so look again before claiming success
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let audit = SystemMetrics.collectProcessAudit()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.busyIDs.remove(id)
                self.apply(audit)
                self.refreshQuickMetrics()
                let l = self.l10n
                let returned = audit.mcpGroups.first { $0.id == group.id }
                if result.signalled == 0 {
                    self.statusBanner = StatusBanner(kind: .warning, message: l.t("تغيّرت عمليات \(group.name) قبل الإيقاف، فلم أوقف شيئًا", "\(group.name) changed before it could be stopped, so nothing was stopped"))
                } else if !result.survivors.isEmpty {
                    self.statusBanner = StatusBanner(kind: .warning, message: l.t("لم يستجب \(group.name) لطلب الإيقاف", "\(group.name) did not respond to the stop request"))
                } else if let returned {
                    let host = returned.clients.joined(separator: "، ")
                    self.statusBanner = StatusBanner(kind: .warning, message: l.t("توقف \(group.name) ثم أعاد \(host) تشغيله", "\(group.name) stopped, then \(host) started it again"))
                } else {
                    self.statusBanner = StatusBanner(kind: .success, message: l.t("توقف \(group.name)، وكان يستهلك \(l.mb(group.memoryMB))", "\(group.name) stopped. It was using \(l.mb(group.memoryMB))"))
                }
            }
        }
    }

    private func quitApp(_ app: AppMemoryUsage) {
        let id = "app.\(app.id)"
        guard let path = app.bundlePath, busyIDs.insert(id).inserted else { return }
        Task {
            let result = await ProcessControl.quitApp(bundlePath: path)
            busyIDs.remove(id)
            let l = l10n
            switch result {
            case .quit:
                statusBanner = StatusBanner(kind: .success, message: l.t("أُغلق \(app.name)، وكان يستهلك \(l.mb(app.memoryMB))", "\(app.name) quit. It was using \(l.mb(app.memoryMB))"))
            case .stillOpen:
                statusBanner = StatusBanner(kind: .warning, message: l.t("ما زال \(app.name) مفتوحًا. ربما ينتظر ردك على نافذة حفظ", "\(app.name) is still open. It may be waiting for you to save"))
            case .notRunning:
                statusBanner = StatusBanner(kind: .success, message: l.t("\(app.name) مغلق بالفعل", "\(app.name) is already closed"))
            case .protected:
                statusBanner = StatusBanner(kind: .warning, message: l.t("\(app.name) من أساسيات macOS ولا يُغلق من هنا", "\(app.name) is part of macOS and is not closed from here"))
            }
            refreshOverview()
        }
    }

    private func eraseSimulator(_ device: SimDevice) {
        guard busyIDs.insert(device.id).inserted else { return }
        let lang = language
        Task.detached(priority: .userInitiated) {
            let before = SystemMetrics.collectQuickSnapshot().diskFreeBytes
            let result = SimulatorService.erase(device)
            let devices = SimulatorService.devices()
            let snap = SystemMetrics.collectQuickSnapshot()
            let l = L10n(lang: lang)
            let label = l.t("محاكي \(device.name)", "Simulator \(device.name)")
            var freed: UInt64 = 0
            var errors: [String] = []
            var skipped: [String] = []
            switch result {
            case .erased(let bytes): freed = bytes
            case .notShutDown: skipped = [label]
            case .failed(let reason): errors = ["\(label): \(reason)"]
            }
            CleanerEngine.appendStructuredLog(result: CleanResult(
                estimatedFreedBytes: freed,
                actualDiskDeltaBytes: Int64(snap.diskFreeBytes) - Int64(before),
                cleanedNames: errors.isEmpty && skipped.isEmpty ? [label] : [],
                skippedNames: skipped,
                errors: errors
            ), mode: "SIM-ERASE")
            let freedBytes = freed
            let logs = CleanerEngine.readRecentLogRecords()

            await MainActor.run { [weak self] in
                guard let self else { return }
                self.busyIDs.remove(device.id)
                self.simulators = devices
                self.recentLogs = logs
                self.refreshQuickMetrics()
                switch result {
                case .erased:
                    self.subtractFromDiskMap(freedBytes, path: "\(CleanerEngine.homeDir)/Library/Developer/CoreSimulator")
                    self.statusBanner = StatusBanner(kind: .success, message: l.t("مُسحت بيانات \(device.name)، وتحرر \(l.bytes(freedBytes))", "\(device.name) was erased, freeing \(l.bytes(freedBytes))"))
                case .notShutDown:
                    self.statusBanner = StatusBanner(kind: .warning, message: l.t("\(device.name) يعمل الآن. أغلقه ثم أعد المحاولة", "\(device.name) is running. Shut it down, then try again"))
                case .failed(let reason):
                    self.statusBanner = StatusBanner(kind: .error, message: l.t("تعذّر مسح \(device.name) (\(reason))", "Could not erase \(device.name) (\(reason))"))
                }
            }
        }
    }

    // MARK: - Disk map (read-only)

    func openDiskTab() {
        Task.detached(priority: .utility) {
            let devices = SimulatorService.devices()
            await MainActor.run { [weak self] in self?.simulators = devices }
        }
        if let map = diskMap, Date().timeIntervalSince(map.scannedAt) < 24 * 3600 { return }
        startDiskScan()
    }

    func startDiskScan() {
        guard diskScanTask == nil else { return }
        diskScanProgress = 0
        diskScanTask = Task.detached(priority: .utility) {
            let map = await DiskMapScanner.scan { value in
                Task { @MainActor [weak self] in
                    guard let self, self.diskScanTask != nil else { return }
                    self.diskScanProgress = max(self.diskScanProgress ?? 0, value)
                }
            }
            if let map { DiskMapScanner.saveCache(map) }
            await MainActor.run { [weak self] in
                guard let self else { return }
                if let map { self.diskMap = map }
                self.diskScanProgress = nil
                self.diskScanTask = nil
            }
        }
    }

    func cancelDiskScan() {
        diskScanTask?.cancel()
    }

    private func subtractFromDiskMap(_ bytes: UInt64, path: String) {
        guard let map = diskMap else { return }
        let items = map.items.map { item in
            item.path == path
                ? DiskItem(category: item.category, title: item.title, path: item.path, bytes: item.bytes > bytes ? item.bytes - bytes : 0)
                : item
        }.sorted { $0.bytes > $1.bytes }
        diskMap = DiskMap(scannedAt: map.scannedAt, items: items)
    }

    func reveal(path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// Lightweight refresh on popover open (~50ms): Mach metrics + native `proc_pid_rusage` MCP/app audit.
    func refreshOverview() {
        guard !isScanningProcesses else { return }
        isScanningProcesses = true
        refreshQuickMetrics()
        recentLogs = CleanerEngine.readRecentLogRecords()

        Task.detached(priority: .utility) {
            let audit = SystemMetrics.collectProcessAudit()
            let sched = ScheduleManager.inspectScheduleStatus()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.apply(audit)
                self.scheduleStatus = sched
                self.autoCleanEnabled = sched.isLoaded
                self.launchAtLogin = ScheduleManager.isLoginItemEnabled()
                self.isScanningProcesses = false
            }
        }
    }

    /// Disk cleanup scan — only runs when opening Clean/AI tab or explicitly forced, cached for 5 minutes!
    func scanCleanupTargetsIfNeeded(force: Bool = false) {
        if !force, let last = lastDiskScanDate, Date().timeIntervalSince(last) < 300, !targets.isEmpty {
            return
        }
        guard !isScanningDisk, !isCleaning else { return }
        isScanningDisk = true
        scanGeneration &+= 1
        let gen = scanGeneration

        Task.detached(priority: .utility) {
            let scanned = CleanerEngine.scanTargets()
            let models = ModelLibrary.installed()
            await MainActor.run { [weak self] in
                guard let self, self.scanGeneration == gen else { return }
                self.targets = scanned
                self.models = models
                self.lastDiskScanDate = Date()
                if !self.hasInitializedSelection {
                    self.selectedTargetIDs = Set(scanned.filter { $0.defaultSelected && !$0.isBlocked && $0.isNonEmpty }.map(\.id))
                    self.hasInitializedSelection = true
                } else {
                    // Prune blocked or emptied items so they can never be silently deleted later!
                    let eligibleIDs = Set(scanned.filter { !$0.isBlocked && $0.isNonEmpty }.map(\.id))
                    self.selectedTargetIDs = self.selectedTargetIDs.intersection(eligibleIDs)
                }
                self.isScanningDisk = false
            }
        }
    }

    func toggleSelection(_ id: String) {
        if selectedTargetIDs.contains(id) {
            selectedTargetIDs.remove(id)
        } else {
            selectedTargetIDs.insert(id)
        }
    }

    private func runConfirmedCleanup() {
        let eligible = eligibleSelectedTargets
        guard !isCleaning, !eligible.isEmpty else { return }
        isCleaning = true
        statusBanner = nil
        scanGeneration &+= 1 // invalidates any stale in-flight scan!
        let idsToClean = Set(eligible.map(\.id))
        let confirmed = Dictionary(uniqueKeysWithValues: eligible.map { ($0.id, $0.paths) })
        let lang = language

        Task.detached(priority: .userInitiated) {
            let result = CleanerEngine.clean(targetIDs: idsToClean, confirmed: confirmed, dryRun: false, language: lang, modeLabel: "MANUAL")
            // Only rescan cleaned targets + merge for speed
            let refreshedSubset = CleanerEngine.scanTargets(onlyIDs: idsToClean)
            let newSnap = SystemMetrics.collectQuickSnapshot()
            let logs = CleanerEngine.readRecentLogRecords()

            await MainActor.run { [weak self] in
                guard let self else { return }
                let byID = Dictionary(uniqueKeysWithValues: refreshedSubset.map { ($0.id, $0) })
                self.targets = self.targets.map { byID[$0.id] ?? $0 }
                self.lastDiskScanDate = Date()
                let stillEligible = Set(self.targets.filter { !$0.isBlocked && $0.isNonEmpty }.map(\.id))
                self.selectedTargetIDs = self.selectedTargetIDs.intersection(stillEligible)
                self.record(newSnap)
                self.recentLogs = logs

                let l = self.l10n
                if result.hasErrors {
                    let msg = l.t(
                        "تحرر \(l.bytes(result.displayFreedBytes)) مع أخطاء: \(result.errors.first ?? "")",
                        "Freed \(SystemMetrics.formatBytes(result.displayFreedBytes)) with errors: \(result.errors.first ?? "")"
                    )
                    self.statusBanner = StatusBanner(kind: .error, message: msg)
                } else if result.displayFreedBytes > 0 {
                    let msg = l.t(
                        "تحرر \(l.bytes(result.displayFreedBytes))",
                        "Freed \(l.bytes(result.displayFreedBytes))"
                    )
                    self.statusBanner = StatusBanner(kind: .success, message: msg)
                } else if !result.skippedNames.isEmpty {
                    let msg = l.t(
                        "لم يُحذف شيء، لأن البرامج المرتبطة بهذه الملفات تعمل الآن",
                        "Nothing was deleted, because the related apps are running"
                    )
                    self.statusBanner = StatusBanner(kind: .warning, message: msg)
                } else {
                    self.statusBanner = StatusBanner(kind: .success, message: l.t("الجهاز نظيف بالفعل", "Already clean"))
                }
                self.isCleaning = false
            }
        }
    }

    func analyzeRisksWithAI() {
        ensureAIKeyLoaded()
        let prompt = l10n.t(
            "حلّل وضع جهازي الآن: لكل هدف تنظيف ذي حجم، هل حذفه آمن أم فيه خطر وما تكلفة استرجاعه؟ وما أفضل إجراء لتخفيف الرام والـ MCPs؟",
            "Analyze my Mac right now: for each non-empty cleanup target, state risk level and recovery cost, and advise how to reduce RAM/MCP pressure safely."
        )
        sendChat(prompt)
    }

    func cancelAIRequest() {
        activeAITask?.cancel()
        activeAITask = nil
        isAskingAI = false
    }

    func sendChat(_ customText: String? = nil) {
        ensureAIKeyLoaded()
        let text = (customText ?? chatInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isAskingAI else { return }
        if !hasAIKey {
            showAISettings = true
            aiError = l10n.t("أدخل مفتاح الـ API واضغط حفظ لتفعيل المستشار", "Enter an API key and click Save first")
            return
        }
        if customText == nil { chatInput = "" }
        aiError = nil
        let historySnapshot = chatMessages
        let userMsg = ChatMessage(isUser: true, text: text)
        chatMessages.append(userMsg)
        isAskingAI = true

        let sysPrompt = AIAdvisorService.buildSystemContext(
            snapshot: snapshot,
            audit: processAudit,
            targets: targets,
            language: language
        )
        let provider = aiProvider
        let key = aiAPIKey
        let model = aiModel
        let baseURL = aiBaseURL

        activeAITask = Task { [weak self] in
            guard let self else { return }
            do {
                let reply = try await AIAdvisorService.send(
                    provider: provider,
                    apiKey: key,
                    model: model,
                    customBaseURL: baseURL,
                    systemPrompt: sysPrompt,
                    history: historySnapshot,
                    userMessage: text
                )
                guard !Task.isCancelled else { return }
                self.chatMessages.append(ChatMessage(isUser: false, text: reply))
                // Cap in-memory chat history to 24 messages so RAM stays bounded
                if self.chatMessages.count > 24 {
                    self.chatMessages = Array(self.chatMessages.suffix(24))
                }
                self.isAskingAI = false
            } catch is CancellationError {
                self.isAskingAI = false
            } catch {
                // Remove failed user message so conversation alternation never breaks, restore text to input for easy retry
                self.chatMessages.removeAll { $0.id == userMsg.id }
                if self.chatInput.isEmpty { self.chatInput = text }
                self.aiError = error.localizedDescription
                self.isAskingAI = false
            }
        }
    }

    func clearChat() {
        cancelAIRequest()
        chatMessages.removeAll()
        aiError = nil
    }

    func updateAutoClean(enabled: Bool, newFrequency: AutoCleanFrequency? = nil) {
        let freq = newFrequency ?? frequency
        let res = ScheduleManager.setAutoClean(enabled: enabled, frequency: freq)
        let verified = ScheduleManager.inspectScheduleStatus()
        scheduleStatus = verified
        autoCleanEnabled = verified.isLoaded
        frequency = verified.frequency

        if res.ok {
            let msg = enabled
                ? l10n.t("تم تفعيل الجدولة والتحقق منها (\(l10n.frequency(freq)))", "Auto-clean verified & enabled (\(l10n.frequency(freq)))")
                : l10n.t("تم إيقاف الجدولة التلقائية", "Auto-clean disabled")
            statusBanner = StatusBanner(kind: .success, message: msg)
        } else {
            statusBanner = StatusBanner(kind: .error, message: res.error ?? l10n.t("فشل تحديث الجدولة", "Failed to update schedule"))
        }
    }

    func updateLaunchAtLogin(enabled: Bool) {
        let res = ScheduleManager.setLoginItem(enabled: enabled)
        launchAtLogin = ScheduleManager.isLoginItemEnabled()
        if !res.ok {
            statusBanner = StatusBanner(kind: .error, message: res.error ?? l10n.t("فشل تحديث التشغيل عند بدء الجهاز", "Failed to update login item"))
        }
    }

    func openClaudeConfig() {
        let url = URL(fileURLWithPath: "\(CleanerEngine.homeDir)/.claude.json")
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openLogFile() {
        let path = CleanerEngine.structuredLogPath
        if !FileManager.default.fileExists(atPath: path) {
            try? "".write(toFile: path, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }
}
