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
    @Published var showCleanConfirmation = false
    @Published var statusBanner: StatusBanner?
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
    private var previousSwapBytes: UInt64?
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
        self.previousSwapBytes = initialSnap.swapUsedBytes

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

        // Pure Mach/sysctl 60-second timer (0 subprocesses!)
        timer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshQuickMetrics()
            }
        }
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
        let prev = previousSwapBytes
        let snap = SystemMetrics.collectQuickSnapshot(previousSwapBytes: prev)
        snapshot = snap
        previousSwapBytes = snap.swapUsedBytes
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
                self.processAudit = audit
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
            await MainActor.run { [weak self] in
                guard let self, self.scanGeneration == gen else { return }
                self.targets = scanned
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

    func runConfirmedCleanup() {
        let eligible = eligibleSelectedTargets
        guard !isCleaning, !eligible.isEmpty else { return }
        showCleanConfirmation = false
        isCleaning = true
        statusBanner = nil
        scanGeneration &+= 1 // invalidates any stale in-flight scan!
        let idsToClean = Set(eligible.map(\.id))
        let lang = language

        Task.detached(priority: .userInitiated) {
            let result = CleanerEngine.clean(targetIDs: idsToClean, dryRun: false, language: lang, modeLabel: "MANUAL")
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
                self.snapshot = newSnap
                self.previousSwapBytes = newSnap.swapUsedBytes
                self.recentLogs = logs

                let l = self.l10n
                if result.hasErrors {
                    let msg = l.t(
                        "حُرّر \(SystemMetrics.formatBytes(result.displayFreedBytes)) مع أخطاء: \(result.errors.first ?? "")",
                        "Freed \(SystemMetrics.formatBytes(result.displayFreedBytes)) with errors: \(result.errors.first ?? "")"
                    )
                    self.statusBanner = StatusBanner(kind: .error, message: msg)
                } else if result.displayFreedBytes > 0 {
                    let msg = l.t(
                        "تم تحرير \(SystemMetrics.formatBytes(result.displayFreedBytes)) بأمان",
                        "Safely freed \(SystemMetrics.formatBytes(result.displayFreedBytes))"
                    )
                    self.statusBanner = StatusBanner(kind: .success, message: msg)
                } else if !result.skippedNames.isEmpty {
                    let msg = l.t(
                        "تم تخطي العناصر النشطة حمايةً لبرامجك",
                        "Skipped active items to protect running apps"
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
