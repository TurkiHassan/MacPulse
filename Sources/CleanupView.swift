import SwiftUI

/// Cleanup targets grouped by what can be done with them now.
struct CleanupView: View {
    @ObservedObject var state: AppState
    private var l: L10n { state.l10n }

    private var available: [CleanupTarget] {
        state.targets.filter { !$0.isBlocked && $0.isNonEmpty }.sorted { $0.sizeBytes > $1.sizeBytes }
    }
    private var automatic: [CleanupTarget] { available.filter { $0.restoreCommand == nil } }
    private var needsCommand: [CleanupTarget] { available.filter { $0.restoreCommand != nil } }
    private var blocked: [CleanupTarget] {
        state.targets.filter { $0.isBlocked && $0.isNonEmpty }.sorted { $0.sizeBytes > $1.sizeBytes }
    }
    private var empty: [CleanupTarget] { state.targets.filter { !$0.isNonEmpty } }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if !state.targets.isEmpty { HStack(alignment: .center) {
                Headline(value: l.bytes(state.totalSelectedBytes), caption: l.t("محددة للتنظيف", "selected"))
                Spacer()
                if state.isCleaning {
                    ProgressView().controlSize(.small)
                } else {
                    Button(l.t("نظّف", "Clean")) { state.pendingAction = .clean }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(state.eligibleSelectedTargets.isEmpty)
                }
            } }

            if state.targets.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(l.t("يقيس الكاشات…", "Measuring caches…")).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
            } else {
                if !automatic.isEmpty { group(l.t("تعود تلقائيًا عند الحاجة", "Recreated automatically"), automatic) }
                if !needsCommand.isEmpty { group(l.t("تعود بأمر تشغّله أنت", "You restore these with a command"), needsCommand) }
                if !state.models.isEmpty { modelNotice }
                if !blocked.isEmpty { group(l.t("محمي الآن", "Protected right now"), blocked) }
                if !empty.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionHeader(title: l.t("نظيف بالفعل", "Already clean"))
                        Text(empty.map(l.targetTitle).joined(separator: l.lang == .ar ? "، " : ", "))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text(l.t(
                    "لا يلمس التنظيف ما أنتجته مشاريعك، مثل مجلدات out وdist، ولا بيئات Python، ولا بيانات Claude وT3 Code.",
                    "Cleaning never touches what your projects produced, such as out and dist folders, Python environments, or Claude and T3 Code data."
                ))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
        }
    }

    /// Information only: there is no way to delete a model from MacPulse.
    private var modelNotice: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionHeader(title: l.t("نماذج على جهازك", "Models on this Mac"), detail: l.bytes(state.models.reduce(0) { $0 + $1.bytes }))
            Text(l.t("للعلم فقط. لا يحذفها MacPulse، لأن سكربتاتك قد تقرؤها مباشرة.", "For your information. MacPulse never deletes them, because your scripts may read them directly."))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(state.models) { model in
                HStack(spacing: 10) {
                    Text(model.name).font(.system(size: 13, weight: .medium))
                    Spacer()
                    Text(l.bytes(model.bytes)).font(.system(size: 13)).monospacedDigit()
                    IconButton(icon: "folder", label: l.t("إظهار في Finder", "Show in Finder")) { state.reveal(path: model.path) }
                }
                .help(model.path)
            }
        }
    }

    private func group(_ title: String, _ targets: [CleanupTarget]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionHeader(title: title, detail: l.bytes(targets.reduce(0) { $0 + $1.sizeBytes }))
            ForEach(targets) { row($0) }
        }
    }

    private func row(_ target: CleanupTarget) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if target.isBlocked {
                Image(systemName: "lock.fill").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 14)
            } else {
                Toggle(isOn: Binding(
                    get: { state.selectedTargetIDs.contains(target.id) },
                    set: { _ in state.toggleSelection(target.id) }
                )) { Text(l.targetTitle(target)) }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .frame(width: 14)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(l.projectPath(target) ?? l.targetTitle(target))
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(blockReason(target) ?? l.targetSubtitle(target))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text(size(target)).font(.system(size: 13)).monospacedDigit()
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onTapGesture { if !target.isBlocked { state.toggleSelection(target.id) } }
    }

    private func blockReason(_ target: CleanupTarget) -> String? {
        if target.containsGitRepo { return l.t("فيه مستودع Git", "Contains a Git repository") }
        if target.containsModels { return l.t("فيه نماذج، ولا يحذفها MacPulse", "Contains models, which MacPulse never deletes") }
        if target.containsEnvironment { return l.t("فيه بيئة Python، ولا يعيدها أمر الاستعادة", "Contains a Python environment, which the command does not restore") }
        if target.isUnreadable { return l.t("تعذّرت قراءة جزء منه، فلن يُحذف", "Part of it cannot be read, so it stays") }
        guard let reason = target.activeGuardReason else { return nil }
        if reason == "ps_unavailable" { return l.guardLabel(reason) }
        return l.t("يعمل \(reason) الآن. أغلقه لتتمكن من تنظيفه", "\(reason) is running. Close it to clean this")
    }

    /// `uv cache prune` keeps the entries still in use, so its size is a ceiling rather than a promise.
    private func size(_ target: CleanupTarget) -> String {
        if case .toolNative = target.action {
            return l.t("حتى \(l.bytes(target.sizeBytes))", "up to \(l.bytes(target.sizeBytes))")
        }
        return l.bytes(target.sizeBytes)
    }
}
