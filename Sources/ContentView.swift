import SwiftUI
import AppKit

enum PulseTab: Int, CaseIterable, Identifiable {
    case overview = 0
    case cleanup = 1
    case advisor = 2
    case schedule = 3

    var id: Int { rawValue }

    func title(_ l: L10n) -> String {
        switch self {
        case .overview: return l.t("النظام", "Overview")
        case .cleanup: return l.t("التنظيف", "Clean")
        case .advisor: return l.t("المستشار", "AI")
        case .schedule: return l.t("الجدولة", "Schedule")
        }
    }
}

struct ContentView: View {
    @ObservedObject var state: AppState
    @State private var selectedTab: PulseTab = .overview

    private var l: L10n { state.l10n }

    var body: some View {
        VStack(spacing: 0) {
            headerView
            Divider()
            Picker("", selection: $selectedTab) {
                ForEach(PulseTab.allCases) { tab in
                    Text(tab.title(l)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .onChange(of: selectedTab) { newTab in
                if newTab == .cleanup || newTab == .advisor {
                    state.scanCleanupTargetsIfNeeded(force: false)
                }
                if newTab == .advisor {
                    state.ensureAIKeyLoaded()
                }
            }

            if let banner = state.statusBanner {
                bannerView(banner)
            }

            if selectedTab == .advisor {
                advisorTab
                    .frame(height: 420)
            } else {
                ScrollView {
                    Group {
                        switch selectedTab {
                        case .overview:
                            overviewTab
                        case .cleanup:
                            cleanupTab
                        case .schedule:
                            scheduleTab
                        case .advisor:
                            EmptyView()
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
                }
                .frame(maxHeight: 420)
            }

            Divider()
            footerView
        }
        .frame(width: 400)
        .environment(\.layoutDirection, state.language.layoutDirection)
        .onAppear {
            state.refreshOverview()
            if selectedTab == .cleanup || selectedTab == .advisor {
                state.scanCleanupTargetsIfNeeded(force: false)
            }
        }
    }

    private func bannerView(_ banner: StatusBanner) -> some View {
        let color: Color = {
            switch banner.kind {
            case .success: return .green
            case .warning: return .orange
            case .error: return .red
            }
        }()
        let icon: String = {
            switch banner.kind {
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        }()

        return HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(banner.message)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button {
                state.statusBanner = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    // MARK: - Header

    private var headerView: some View {
        HStack {
            HStack(spacing: 8) {
                Image(systemName: "cpu.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("MacPulse")
                        .font(.headline)
                    Text(l.t("شغال منذ \(l.uptime(state.snapshot.uptimeSeconds))", "Uptime \(l.uptime(state.snapshot.uptimeSeconds))"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 6) {
                Button(state.language.toggleLabel) {
                    state.toggleLanguage()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(l.t("التبديل للإنجليزية", "Switch to Arabic"))

                Button {
                    state.refreshOverview()
                    if selectedTab == .cleanup || selectedTab == .advisor {
                        state.scanCleanupTargetsIfNeeded(force: true)
                    }
                } label: {
                    if state.isScanningProcesses || state.isScanningDisk {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(l.t("تحديث الفحص", "Refresh"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Overview Tab

    private var overviewTab: some View {
        VStack(spacing: 12) {
            metricCard(
                title: l.t("مساحة القرص", "Disk Space"),
                icon: "internaldrive.fill",
                badge: state.snapshot.isDiskLow ? l.t("منخفضة", "Low") : l.t("جيدة", "Healthy"),
                badgeColor: state.snapshot.isDiskLow ? .red : .green
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(l.t("المتاح: \(SystemMetrics.formatBytes(state.snapshot.diskFreeBytes))", "Free: \(SystemMetrics.formatBytes(state.snapshot.diskFreeBytes))"))
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                        Spacer()
                        Text(l.t("\(Int(state.snapshot.diskUsedPercent * 100))% مستخدم", "\(Int(state.snapshot.diskUsedPercent * 100))% used"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    ProgressView(value: state.snapshot.diskUsedPercent)
                        .tint(state.snapshot.diskUsedPercent > 0.88 ? .red : (state.snapshot.diskUsedPercent > 0.78 ? .orange : .blue))
                }
            }

            metricCard(
                title: l.t("الذاكرة (RAM \(String(format: "%.0f", state.snapshot.ramTotalGB)) GB)", "Memory (RAM \(String(format: "%.0f", state.snapshot.ramTotalGB)) GB)"),
                icon: "memorychip.fill",
                badge: l.pressure(state.snapshot.pressureLevel),
                badgeColor: pressureColor(state.snapshot.pressureLevel)
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(l.t("المستخدم: \(String(format: "%.1f", state.snapshot.ramUsedGB)) GB", "Used: \(String(format: "%.1f", state.snapshot.ramUsedGB)) GB"))
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                        Spacer()
                        Text("Swap: \(String(format: "%.2f", state.snapshot.swapUsedGB)) GB")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(state.snapshot.swapDeltaMB >= 250 ? .orange : .secondary)
                            .monospacedDigit()
                    }
                    ProgressView(value: state.snapshot.ramUsedPercent)
                        .tint(pressureColor(state.snapshot.pressureLevel))
                    HStack {
                        Text(l.t("مضغوط: \(String(format: "%.1f", state.snapshot.compressedGB)) GB", "Compressed: \(String(format: "%.1f", state.snapshot.compressedGB)) GB"))
                        Spacer()
                        Text(l.t("تطبيقات: \(SystemMetrics.formatBytes(state.snapshot.appRAMBytes))", "App: \(SystemMetrics.formatBytes(state.snapshot.appRAMBytes))"))
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
            }

            if let audit = state.processAudit {
                metricCard(
                    title: l.t("مراقب سيرفرات MCP", "MCP Server Watchdog"),
                    icon: "server.rack",
                    badge: audit.isMCPBloated ? l.t("مرتفع", "High") : l.t("طبيعي", "Normal"),
                    badgeColor: audit.isMCPBloated ? .orange : .green
                ) {
                    if audit.mcpGroups.isEmpty {
                        Text(l.t("لا توجد سيرفرات MCP نشطة حالياً", "No active MCP servers right now"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(spacing: 6) {
                            HStack {
                                Text(l.t("الإجمالي: \(SystemMetrics.formatMB(audit.totalMCPMemoryMB))", "Total: \(SystemMetrics.formatMB(audit.totalMCPMemoryMB))"))
                                    .font(.caption.weight(.semibold))
                                    .monospacedDigit()
                                Spacer()
                                Text(l.t("\(audit.totalMCPServerCount) سيرفر (\(audit.totalMCPProcessCount) عملية)", "\(audit.totalMCPServerCount) servers (\(audit.totalMCPProcessCount) procs)"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Divider()
                            ForEach(audit.mcpGroups.prefix(6)) { group in
                                VStack(alignment: .leading, spacing: 1) {
                                    HStack {
                                        Text(group.name)
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                        Text("×\(group.serverCount)")
                                            .font(.caption2)
                                            .foregroundStyle(group.serverCount > 1 ? .orange : .secondary)
                                        Spacer()
                                        Text(SystemMetrics.formatMB(group.memoryMB))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(group.memoryMB >= 300 ? .orange : .primary)
                                    }
                                    if !group.clients.isEmpty {
                                        Text(group.clients.joined(separator: " • "))
                                            .font(.system(size: 9))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            if audit.isMCPBloated {
                                HStack {
                                    Text(l.t("أعد تشغيل Claude/T3 لتفريغ النسخ القديمة", "Restart Claude/T3 to clear old copies"))
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                    Spacer()
                                    Button(l.t("الإعدادات", "Config")) {
                                        state.openClaudeConfig()
                                    }
                                    .buttonStyle(.link)
                                    .font(.caption2)
                                }
                                .padding(.top, 2)
                            }
                        }
                    }
                }

                if !audit.topApps.isEmpty {
                    metricCard(
                        title: l.t("أكثر التطبيقات استهلاكاً للرام", "Top Memory Consumers"),
                        icon: "app.badge.checkmark",
                        badge: nil,
                        badgeColor: .secondary
                    ) {
                        VStack(spacing: 5) {
                            ForEach(audit.topApps) { app in
                                HStack {
                                    Text(app.name)
                                        .font(.caption)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(SystemMetrics.formatMB(app.memoryMB))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Cleanup Tab

    private var cleanupTab: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(l.t("القابل للتنظيف الآمن الآن", "Eligible to Clean Now"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(SystemMetrics.formatBytes(state.totalSelectedBytes))
                        .font(.title3.weight(.bold))
                        .monospacedDigit()
                }
                Spacer()
                Button {
                    state.showCleanConfirmation = true
                } label: {
                    if state.isCleaning {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.horizontal, 8)
                    } else {
                        Label(l.t("تنظيف المحدد", "Clean Selected"), systemImage: "sparkles")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.isCleaning || state.eligibleSelectedTargets.isEmpty)
            }
            .padding(11)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))

            // Explicit Confirmation Card listing exact items & sizes before deleting
            if state.showCleanConfirmation {
                let items = state.eligibleSelectedTargets
                VStack(alignment: .leading, spacing: 6) {
                    Text(l.t("تأكيد تنظيف العناصر التالية:", "Confirm cleaning these items:"))
                        .font(.caption.weight(.semibold))
                    ForEach(items) { item in
                        HStack {
                            Text("• \(l.targetTitle(item))")
                                .font(.caption2)
                            Spacer()
                            Text(SystemMetrics.formatBytes(item.sizeBytes))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Spacer()
                        Button(l.t("إلغاء", "Cancel")) {
                            state.showCleanConfirmation = false
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(l.t("تأكيد الحذف", "Confirm Clean")) {
                            state.runConfirmedCleanup()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
                    }
                    .padding(.top, 4)
                }
                .padding(10)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }

            HStack(spacing: 6) {
                Image(systemName: "shield.checkered")
                    .foregroundStyle(.green)
                    .font(.caption)
                Text(l.t(
                    "محمي بقائمة مسارات صارمة: لا يمس T3 Code أو Claude أو ~/.npm/_npx أو مستودعات Git",
                    "Strict allowlist: never touches T3 Code, Claude, ~/.npm/_npx, symlinks, or Git repos"
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if state.isScanningDisk && state.targets.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(l.t("جاري فحص الكاشات...", "Scanning caches..."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 20)
            } else {
                VStack(spacing: 6) {
                    ForEach(state.targets) { target in
                        cleanupRow(target)
                    }
                }
            }
        }
    }

    private func cleanupRow(_ target: CleanupTarget) -> some View {
        let isSelected = state.selectedTargetIDs.contains(target.id)
        let disabled = target.isBlocked || !target.isNonEmpty

        return HStack(spacing: 10) {
            Button {
                if !disabled { state.toggleSelection(target.id) }
            } label: {
                Image(systemName: isSelected && !disabled ? "checkmark.square.fill" : "square")
                    .font(.system(size: 15))
                    .foregroundStyle(disabled ? Color.secondary.opacity(0.4) : (isSelected ? Color.accentColor : Color.secondary))
            }
            .buttonStyle(.plain)
            .disabled(disabled)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(l.targetTitle(target))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    if target.containsGitRepo {
                        Text("Git")
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.red.opacity(0.18), in: Capsule())
                            .foregroundStyle(.red)
                    } else if let reason = target.activeGuardReason {
                        Text(l.guardLabel(reason))
                            .font(.system(size: 9, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.orange.opacity(0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text(l.targetSubtitle(target))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(!target.isNonEmpty ? l.t("نظيف", "Clean") : SystemMetrics.formatBytes(target.sizeBytes))
                .font(.caption.monospacedDigit())
                .foregroundStyle(!target.isNonEmpty ? Color.secondary.opacity(0.5) : Color.primary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - AI Risk Advisor Tab

    private var advisorTab: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    state.analyzeRisksWithAI()
                } label: {
                    Label(l.t("حلّل المخاطر الآن", "Analyze Risks Now"), systemImage: "wand.and.stars")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(state.isAskingAI)

                Spacer()

                if state.isAskingAI {
                    Button(l.t("إيقاف", "Stop")) {
                        state.cancelAIRequest()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if !state.chatMessages.isEmpty {
                    Button {
                        state.clearChat()
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(l.t("مسح المحادثة", "Clear chat"))
                }

                Button {
                    state.showAISettings.toggle()
                } label: {
                    Label(state.hasAIKey ? (state.aiProvider.displayName.components(separatedBy: " ").first ?? "API") : l.t("ربط نموذج", "Setup AI"), systemImage: "key.fill")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)

            // Only show settings when explicitly opened (never vanishes mid-typing!)
            if state.showAISettings {
                aiSettingsCard
                    .padding(.horizontal, 14)
            }

            if let err = state.aiError {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if state.chatMessages.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Label(l.t("مستشار سحابي للقراءة فقط (بدون نموذج محلي)", "Read-Only Cloud Advisor (No Local Model)"), systemImage: "lock.shield")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(l.t(
                                    "يرسل ملخصاً فقط من الرام والقرص والـ MCPs وأهداف التنظيف إلى المزود السحابي الذي تختاره لتقييم مخاطر الحذف. لا يحذف أي ملف بنفسه أبداً.",
                                    "Sends only RAM, disk, MCP, and cleanup-target telemetry to your chosen cloud provider to assess deletion risks. Never deletes files on its own."
                                ))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
                        } else {
                            ForEach(state.chatMessages) { msg in
                                HStack {
                                    if msg.isUser { Spacer(minLength: 36) }
                                    Text(msg.text)
                                        .font(.caption)
                                        .textSelection(.enabled)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(
                                            msg.isUser ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 10)
                                        )
                                    if !msg.isUser { Spacer(minLength: 20) }
                                }
                                .id(msg.id)
                            }
                        }

                        if state.isAskingAI {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(l.t("جاري التحليل...", "Analyzing..."))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .id("loading")
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                }
                .onChange(of: state.chatMessages.count) { _ in
                    if let last = state.chatMessages.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }

            HStack(spacing: 6) {
                TextField(l.t("اسأل عن مخاطر الحذف أو ضغط الرام...", "Ask about deletion risk or RAM pressure..."), text: $state.chatInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .onSubmit { state.sendChat() }

                Button {
                    state.sendChat()
                } label: {
                    Image(systemName: "paperplane.fill")
                        .font(.caption)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(state.isAskingAI || state.chatInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }
    }

    private var aiSettingsCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            Picker(l.t("المزود", "Provider"), selection: Binding(
                get: { state.aiProvider },
                set: { state.selectAIProvider($0) }
            )) {
                ForEach(AIProvider.allCases) { p in
                    Text(p.displayName).tag(p)
                }
            }
            .font(.caption)

            SecureField(l.t("مفتاح API (يُحفظ في Keychain)", "API Key (stored in Keychain)"), text: $state.aiAPIKey)
                .textFieldStyle(.roundedBorder)
                .font(.caption)
                .environment(\.layoutDirection, .leftToRight)

            TextField(l.t("اسم النموذج", "Model ID"), text: $state.aiModel)
                .textFieldStyle(.roundedBorder)
                .font(.caption)
                .environment(\.layoutDirection, .leftToRight)

            if state.aiProvider == .openai {
                TextField(l.t("رابط HTTPS اختياري (OpenRouter / Proxy)", "Optional HTTPS Base URL"), text: $state.aiBaseURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .environment(\.layoutDirection, .leftToRight)
            }

            HStack {
                Button {
                    state.testAIConnection()
                } label: {
                    if state.isTestingAI {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(l.t("اختبر الاتصال", "Test"))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(state.isTestingAI || !state.hasAIKey)

                Spacer()

                Button(l.t("حفظ", "Save")) {
                    state.saveAISettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Schedule Tab

    private var scheduleTab: some View {
        VStack(spacing: 12) {
            metricCard(
                title: l.t("التنظيف الدوري التلقائي (launchd)", "Periodic Auto-Clean (launchd)"),
                icon: "calendar.badge.clock",
                badge: state.autoCleanEnabled ? l.t("مفعّل ومؤكّد", "Verified") : l.t("متوقف", "Off"),
                badgeColor: state.autoCleanEnabled ? .green : .secondary
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(l.t("تشغيل التنظيف الآمن تلقائياً في الخلفية", "Run safe cleanup automatically in background"), isOn: Binding(
                        get: { state.autoCleanEnabled },
                        set: { state.updateAutoClean(enabled: $0) }
                    ))
                    .font(.caption)

                    Picker(l.t("التكرار", "Schedule"), selection: Binding(
                        get: { state.frequency },
                        set: { state.updateAutoClean(enabled: true, newFrequency: $0) }
                    )) {
                        ForEach(AutoCleanFrequency.allCases) { freq in
                            Text(l.frequency(freq)).tag(freq)
                        }
                    }
                    .font(.caption)
                    .disabled(!state.autoCleanEnabled)

                    if let last = state.scheduleStatus.lastSuccessDate {
                        Text(l.t("آخر نجاح تلقائي: \(last.formatted(date: .abbreviated, time: .shortened))", "Last auto success: \(last.formatted(date: .abbreviated, time: .shortened))"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Text(l.t(
                        "يعمل عبر launchd (bootstrap) حتى لو أغلقت التطبيق، ويرسل إشعار macOS عند تحرير 50 MB فأكثر، ولا يمس Xcode DerivedData أو scratch أو التطبيقات النشطة.",
                        "Managed via launchd bootstrap even when closed, notifies when ≥50 MB freed, and excludes DerivedData, scratch, and active apps."
                    ))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            }

            metricCard(
                title: l.t("تشغيل التطبيق", "Startup"),
                icon: "power",
                badge: nil,
                badgeColor: .secondary
            ) {
                Toggle(l.t("فتح MacPulse عند تسجيل الدخول (SMAppService)", "Launch MacPulse at login (SMAppService)"), isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { state.updateLaunchAtLogin(enabled: $0) }
                ))
                .font(.caption)
            }

            metricCard(
                title: l.t("آخر عمليات التنظيف", "Recent Cleanup Log"),
                icon: "doc.text",
                badge: nil,
                badgeColor: .secondary
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    if state.recentLogs.isEmpty {
                        Text(l.t("لا توجد عمليات مسجّلة بعد", "No cleanup runs logged yet"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(state.recentLogs.prefix(4), id: \.timestamp) { rec in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text("[\(rec.mode)]")
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    Text(SystemMetrics.formatBytes(rec.actualDiskDeltaBytes > 0 ? UInt64(rec.actualDiskDeltaBytes) : rec.estimatedFreedBytes))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(rec.errors.isEmpty ? .green : .orange)
                                    Spacer()
                                    Text(String(rec.timestamp.prefix(16)))
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                if !rec.errors.isEmpty {
                                    Text(rec.errors.first ?? "")
                                        .font(.system(size: 9))
                                        .foregroundStyle(.red)
                                        .lineLimit(1)
                                }
                            }
                            .environment(\.layoutDirection, .leftToRight)
                        }
                    }
                    HStack {
                        Spacer()
                        Button(l.t("فتح ملف السجل", "Open Log File")) {
                            state.openLogFile()
                        }
                        .buttonStyle(.link)
                        .font(.caption2)
                    }
                }
            }
        }
    }

    // MARK: - Footer & Helpers

    private var footerView: some View {
        HStack {
            Text(l.t("صُنع لبيئة التطوير والـ AI", "Built for Dev & AI workflows"))
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Spacer()
            Button(l.t("إنهاء MacPulse", "Quit MacPulse")) {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func metricCard<Content: View>(
        title: String,
        icon: String,
        badge: String?,
        badgeColor: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(badgeColor.opacity(0.16), in: Capsule())
                        .foregroundStyle(badgeColor)
                }
            }
            content()
        }
        .padding(11)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
    }

    private func pressureColor(_ level: MemoryPressureLevel) -> Color {
        switch level {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }
}
