import SwiftUI
import AppKit

enum PulseTab: Int, CaseIterable, Identifiable {
    case now, disk, cleanup, advisor, settings

    var id: Int { rawValue }

    func title(_ l: L10n) -> String {
        switch self {
        case .now: return l.t("الذاكرة", "Memory")
        case .disk: return l.t("القرص", "Disk")
        case .cleanup: return l.t("التنظيف", "Clean")
        case .advisor: return l.t("المستشار", "Advisor")
        case .settings: return l.t("الإعدادات", "Settings")
        }
    }

    var icon: String {
        switch self {
        case .now: return "memorychip"
        case .disk: return "internaldrive"
        case .cleanup: return "sparkles"
        case .advisor: return "text.bubble"
        case .settings: return "gearshape"
        }
    }
}

struct ContentView: View {
    @ObservedObject var state: AppState
    @State private var selectedTab: PulseTab

    init(state: AppState, tab: PulseTab = .now) {
        self.state = state
        _selectedTab = State(initialValue: tab)
    }

    private var l: L10n { state.l10n }

    var body: some View {
        VStack(spacing: 0) {
            header
            tabBar
            Divider()
            if let banner = state.statusBanner { bannerView(banner) }
            Group {
                if selectedTab == .advisor {
                    AdvisorView(state: state).padding(.top, 14)
                } else {
                    ScrollView {
                        Group {
                            switch selectedTab {
                            case .now: NowView(state: state)
                            case .disk: DiskView(state: state)
                            case .cleanup: CleanupView(state: state)
                            case .settings: SettingsView(state: state)
                            case .advisor: EmptyView()
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                    }
                    .id(selectedTab)
                }
            }
            .frame(maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 440, height: 620)
        .overlay { if let action = state.pendingAction { ConfirmPanel(state: state, action: action) } }
        .environment(\.layoutDirection, state.language.layoutDirection)
        .environment(\.locale, Locale(identifier: state.language == .ar ? "ar_SA@calendar=gregorian;numbers=latn" : "en_US"))
        .onAppear {
            state.refreshOverview()
            prepare(selectedTab)
        }
        .onDisappear { state.pendingAction = nil }
    }

    private func prepare(_ tab: PulseTab, force: Bool = false) {
        switch tab {
        case .disk: state.openDiskTab()
        case .cleanup: state.scanCleanupTargetsIfNeeded(force: force)
        case .advisor:
            state.scanCleanupTargetsIfNeeded(force: force)
            state.ensureAIKeyLoaded()
        case .now, .settings: break
        }
    }

    // MARK: - Verdict

    private var header: some View {
        let verdict = state.verdict
        let look = Palette.verdict(verdict.level)
        return HStack(spacing: 11) {
            Image(systemName: look.icon)
                .font(.system(size: 24))
                .foregroundStyle(look.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verdict.title).font(.system(size: 16, weight: .semibold))
                Text(verdict.detail).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            if state.isScanningProcesses || state.isScanningDisk {
                ProgressView().controlSize(.small).frame(width: 26, height: 24)
            } else {
                IconButton(icon: "arrow.clockwise", label: l.t("تحديث", "Refresh")) {
                    state.refreshOverview()
                    prepare(selectedTab, force: true)
                }
                .keyboardShortcut("r")
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(PulseTab.allCases) { tab in
                let selected = tab == selectedTab
                Button {
                    selectedTab = tab
                    prepare(tab)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon).font(.system(size: 11, weight: .medium))
                        Text(tab.title(l)).font(.system(size: 12, weight: selected ? .semibold : .regular)).lineLimit(1)
                    }
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                    .background(Color.primary.opacity(selected ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(tab.rawValue + 1)")))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    // MARK: - Result of the last action

    private func bannerView(_ banner: StatusBanner) -> some View {
        let look: (color: Color, icon: String) = {
            switch banner.kind {
            case .success: return Palette.verdict(.good)
            case .warning: return Palette.verdict(.warning)
            case .error: return Palette.verdict(.critical)
            }
        }()
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: look.icon).foregroundStyle(look.color)
            Text(banner.message).fixedSize(horizontal: false, vertical: true)
            Spacer()
            IconButton(icon: "xmark", label: l.t("إخفاء", "Dismiss")) { state.statusBanner = nil }
        }
        .font(.system(size: 12))
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.vertical, 7)
        .background(look.color.opacity(0.13))
    }

    private var footer: some View {
        HStack {
            Text("MacPulse \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
            Text("·")
            Text(l.t("الجهاز يعمل منذ \(l.uptime(state.snapshot.uptimeSeconds))", "Mac up for \(l.uptime(state.snapshot.uptimeSeconds))"))
            Spacer()
            Button(l.t("إنهاء", "Quit")) { NSApplication.shared.terminate(nil) }
                .buttonStyle(.plain)
                .keyboardShortcut("q")
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
    }
}

// MARK: - Confirmation

/// Drawn inside the popover: a system alert would take focus and close a menu bar window.
struct ConfirmPanel: View {
    @ObservedObject var state: AppState
    let action: PendingAction
    private var l: L10n { state.l10n }

    private struct Copy {
        let title: String
        let message: String
        let verb: String
        var items: [(name: String, value: String)] = []
        var isIrreversible = false
    }

    private var copy: Copy {
        switch action {
        case .clean:
            let targets = state.eligibleSelectedTargets.sorted { $0.sizeBytes > $1.sizeBytes }
            let total = l.bytes(targets.reduce(0) { $0 + $1.sizeBytes })
            let manual = targets.contains { $0.restoreCommand != nil }
            return Copy(
                title: l.t("تنظيف \(l.items(targets.count))، \(total)؟", "Clean \(l.items(targets.count)), \(total)?"),
                message: manual
                    ? l.t("بعضها لا يعود إلا بأمر تشغّله. ستجد الأوامر في الإعدادات، ضمن آخر العمليات.", "Some only come back with a command. You will find the commands in Settings, under Recent activity.")
                    : l.t("تُنشئ البرامج هذه الملفات من جديد عند الحاجة، وقد تعيد تنزيل بعضها.", "Apps recreate these files when needed, and may download some again."),
                verb: l.t("نظّف", "Clean"),
                items: targets.map { (l.targetTitle($0), l.bytes($0.sizeBytes)) }
            )
        case .stopMCP(let group):
            let hosts = group.clients.filter { $0 != "Other" }.joined(separator: l.t(" و", " and "))
            return Copy(
                title: l.t("إيقاف \(group.name)؟", "Stop \(group.name)?"),
                message: hosts.isEmpty
                    ? l.t("ستتوقف أدواته في أي جلسة تستخدمه الآن.", "Its tools stop working in any session using them now.")
                    : l.t("ستتوقف أدواته في جلسات \(hosts) المفتوحة، وقد يعيد البرنامج تشغيله.", "Its tools stop working in open \(hosts) sessions, and the app may start it again."),
                verb: l.t("أوقف", "Stop"),
                items: zip(group.commands, group.processes).map { ($0, "PID \($1.pid)") }
            )
        case .quitApp(let app):
            return Copy(
                title: l.t("إغلاق \(app.name)؟", "Quit \(app.name)?"),
                message: ["Claude", "Codex", "Antigravity", "Terminal", "iTerm"].contains(app.name) || app.name.hasPrefix("T3 Code")
                    ? l.t("ستتوقف الجلسات والمهام التي تعمل فيه الآن.", "Sessions and tasks running in it will stop.")
                    : l.t("يُغلق كما لو ضغطت ‎⌘Q، فيمكنه أن يسألك عن حفظ عملك.", "It quits as if you pressed ⌘Q, so it can still ask you to save."),
                verb: l.t("أغلق", "Quit")
            )
        case .eraseSimulator(let device):
            return Copy(
                title: l.t("مسح بيانات \(device.name)؟", "Erase \(device.name)?"),
                message: l.t("تُحذف التطبيقات المثبتة فيه وبياناتها نهائيًا، ويبقى المحاكي نفسه.", "Its installed apps and their data are deleted for good. The simulator itself stays."),
                verb: l.t("امسح البيانات", "Erase"),
                items: [(device.runtime, l.bytes(device.bytes))],
                isIrreversible: true
            )
        }
    }

    var body: some View {
        let copy = copy
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.28)
                .contentShape(Rectangle())
                .onTapGesture { state.pendingAction = nil }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 10) {
                Text(copy.title).font(.system(size: 15, weight: .semibold))
                Text(copy.message)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if copy.items.count > 8 {
                    // Cuts the ninth row in half, so it is plain that the list scrolls
                    ScrollView { itemList(copy.items) }.frame(height: 182)
                } else {
                    itemList(copy.items)
                }
                HStack(spacing: 8) {
                    Spacer()
                    Button(l.t("إلغاء", "Cancel")) { state.pendingAction = nil }
                        .keyboardShortcut(.cancelAction)
                    Button(copy.verb) { state.confirmPendingAction() }
                        .buttonStyle(.borderedProminent)
                        .tint(copy.isIrreversible ? Palette.critical : .accentColor)
                }
                .controlSize(.large)
                .padding(.top, 4)
            }
            .padding(18)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
            .padding(10)
            .accessibilityAddTraits(.isModal)
        }
    }

    private func itemList(_ items: [(name: String, value: String)]) -> some View {
        VStack(spacing: 7) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack {
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(item.value).monospacedDigit()
                }
                .font(.system(size: 12))
            }
        }
    }
}
