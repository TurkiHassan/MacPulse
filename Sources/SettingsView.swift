import SwiftUI

struct SettingsView: View {
    @ObservedObject var state: AppState
    private var l: L10n { state.l10n }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: l.t("التنظيف التلقائي", "Automatic cleaning"))
                settingRow(l.t("نظّف في الخلفية", "Clean in the background"), isOn: Binding(
                    get: { state.autoCleanEnabled },
                    set: { state.updateAutoClean(enabled: $0) }
                ))
                HStack {
                    Text(l.t("الموعد", "Schedule"))
                    Spacer()
                    Picker(l.t("الموعد", "Schedule"), selection: Binding(
                        get: { state.frequency },
                        set: { state.updateAutoClean(enabled: true, newFrequency: $0) }
                    )) {
                        ForEach(AutoCleanFrequency.allCases) { Text(l.frequency($0)).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .disabled(!state.autoCleanEnabled)
                }
                Text(l.t(
                    "يعمل حتى لو كان MacPulse مغلقًا، ويتخطى ملفات البرامج المفتوحة، ولا يمسح المحاكيات ولا DerivedData.",
                    "Runs even when MacPulse is closed, skips files of open apps, and never erases simulators or DerivedData."
                ))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: l.t("عام", "General"))
                settingRow(l.t("افتح MacPulse عند تسجيل الدخول", "Open MacPulse at login"), isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { state.updateLaunchAtLogin(enabled: $0) }
                ))
                HStack {
                    Text(l.t("اللغة", "Language"))
                    Spacer()
                    Picker(l.t("اللغة", "Language"), selection: Binding(
                        get: { state.language },
                        set: { if $0 != state.language { state.toggleLanguage() } }
                    )) {
                        Text("العربية").tag(AppLanguage.ar)
                        Text("English").tag(AppLanguage.en)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                HStack {
                    Text(l.t("إعدادات MCP في Claude", "Claude MCP settings"))
                    Spacer()
                    Button(l.t("إظهار في Finder", "Show in Finder")) { state.openClaudeConfig() }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    SectionHeader(title: l.t("آخر العمليات", "Recent activity"))
                    Button(l.t("السجل الكامل", "Full log")) { state.openLogFile() }.controlSize(.small)
                }
                let logs = state.recentLogs.filter { $0.mode != "DRY-RUN" }
                if logs.isEmpty {
                    Text(l.t("لم يُنظَّف شيء بعد", "Nothing has been cleaned yet")).foregroundStyle(.secondary)
                } else {
                    ForEach(logs.prefix(5), id: \.timestamp) { logRow($0) }
                }
            }
        }
        .font(.system(size: 13))
        .controlSize(.small)
    }

    private func settingRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch)
        }
    }

    private func logRow(_ record: CleanLogRecord) -> some View {
        let freed = record.actualDiskDeltaBytes > 0 ? UInt64(record.actualDiskDeltaBytes) : record.estimatedFreedBytes
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(modeTitle(record.mode)).font(.system(size: 13, weight: .medium))
                Text(date(record.timestamp)).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Text(l.bytes(freed)).monospacedDigit()
            }
            if let error = record.errors.first {
                Label(error, systemImage: "exclamationmark.octagon.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else if !record.skipped.isEmpty {
                Text(l.t("تخطّى: ", "Skipped: ") + record.skipped.joined(separator: l.lang == .ar ? "، " : ", "))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(record.skipped.joined(separator: "\n"))
            }
            if let lines = record.restore, !lines.isEmpty {
                Button(l.t("انسخ أوامر الاستعادة", "Copy restore commands")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
                    state.statusBanner = StatusBanner(kind: .success, message: l.t("نُسخت الأوامر. الصقها في Terminal", "Commands copied. Paste them into Terminal"))
                }
                .help(lines.joined(separator: "\n"))
            }
        }
        .padding(.vertical, 3)
    }

    private func modeTitle(_ mode: String) -> String {
        switch mode {
        case "AUTO-CLEAN": return l.t("تنظيف تلقائي", "Automatic clean")
        case "MANUAL": return l.t("تنظيف يدوي", "Manual clean")
        case "SIM-ERASE": return l.t("مسح محاكٍ", "Simulator erased")
        default: return mode
        }
    }

    private func date(_ timestamp: String) -> String {
        guard let date = ISO8601DateFormatter().date(from: timestamp) else { return timestamp }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: l.lang == .ar ? "ar_SA@calendar=gregorian;numbers=latn" : "en_US")
        formatter.setLocalizedDateFormatFromTemplate("d MMM h:mm a")
        return formatter.string(from: date)
    }
}
