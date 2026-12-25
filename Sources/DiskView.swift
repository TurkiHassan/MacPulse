import SwiftUI

/// Where the disk space went. Read-only, apart from erasing a simulator after confirmation.
struct DiskView: View {
    @ObservedObject var state: AppState
    @State private var filter: DiskCategory?
    private var l: L10n { state.l10n }

    private var usedBytes: UInt64 {
        state.snapshot.diskTotalBytes > state.snapshot.diskFreeBytes ? state.snapshot.diskTotalBytes - state.snapshot.diskFreeBytes : 0
    }

    private var segments: [BarSegment] {
        let free = BarSegment(id: "free", name: l.t("متاحة", "Available"), bytes: state.snapshot.diskFreeBytes, color: .clear, isFree: true)
        guard let map = state.diskMap else {
            return [BarSegment(id: "used", name: l.t("مستخدمة", "Used"), bytes: usedBytes, color: Palette.neutral), free]
        }
        let measured = DiskCategory.allCases.map {
            BarSegment(id: $0.rawValue, name: l.category($0), bytes: map.total($0), color: Palette.category($0), labelColor: $0 == .caches ? .black : .white)
        }
        let rest = usedBytes > map.measuredBytes ? usedBytes - map.measuredBytes : 0
        return measured + [BarSegment(id: "rest", name: l.t("النظام وملفاتك", "macOS and your files"), bytes: rest, color: Palette.neutral), free]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
                Headline(
                    value: l.bytes(state.snapshot.diskFreeBytes),
                    caption: l.t("متاحة من \(l.bytes(state.snapshot.diskTotalBytes))", "available of \(l.bytes(state.snapshot.diskTotalBytes))")
                )
                SegmentBar(segments: segments, l: l)
                scanStatus
            }
            if let map = state.diskMap { largest(map) }
            if !state.simulators.isEmpty { simulatorList }
        }
    }

    @ViewBuilder
    private var scanStatus: some View {
        if let progress = state.diskScanProgress {
            HStack(spacing: 10) {
                Text(l.t("يقيس المجلدات…", "Measuring folders…"))
                ProgressView(value: progress)
                Button(l.t("إيقاف", "Stop")) { state.cancelDiskScan() }.controlSize(.small)
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        } else {
            HStack(alignment: .firstTextBaseline) {
                Text(l.t(
                    "لا يقرأ MacPulse المستندات والتنزيلات والصور، فحجمها ضمن «النظام وملفاتك».",
                    "MacPulse does not read Documents, Downloads or Pictures. They count under “macOS and your files”."
                ))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button(state.diskMap == nil ? l.t("قِس الآن", "Measure") : l.t("أعد القياس", "Measure again")) { state.startDiskScan() }
                    .controlSize(.small)
            }
            .font(.system(size: 11))
        }
    }

    private func largest(_ map: DiskMap) -> some View {
        let items = map.items.filter { (filter == nil || $0.category == filter) && $0.bytes >= 50 * 1_048_576 }.prefix(12)
        let top = Double(items.first?.bytes ?? 1)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                SectionHeader(title: l.t("الأكبر حجمًا", "Largest"))
                Picker(l.t("التصنيف", "Category"), selection: $filter) {
                    Text(l.t("كل التصنيفات", "All categories")).tag(DiskCategory?.none)
                    ForEach(DiskCategory.allCases) { Text(l.category($0)).tag(DiskCategory?.some($0)) }
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
            ForEach(items) { item in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(l.diskItemTitle(item)).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Text(l.category(item.category)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(l.bytes(item.bytes)).font(.system(size: 13)).monospacedDigit()
                        }
                        Meter(fraction: Double(item.bytes) / max(1, top), color: Palette.category(item.category))
                    }
                    Group {
                        if item.path != DiskMapScanner.runtimesPath {
                            IconButton(icon: "folder", label: l.t("إظهار في Finder", "Show in Finder")) { state.reveal(path: item.path) }
                        } else {
                            Color.clear.frame(height: 1)
                        }
                    }
                    .frame(width: 26)
                }
                .padding(.vertical, 6)
                .help(item.path == DiskMapScanner.runtimesPath ? "Xcode › Settings › Components" : item.path)
            }
        }
    }

    private var simulatorList: some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionHeader(title: l.t("المحاكيات", "Simulators"), detail: l.bytes(state.simulators.reduce(0) { $0 + $1.bytes }))
            ForEach(state.simulators) { device in
                HStack(spacing: 10) {
                    Text(device.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(device.canErase ? device.runtime : l.t("\(device.runtime) · يعمل الآن", "\(device.runtime) · running"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(l.bytes(device.bytes)).font(.system(size: 13)).monospacedDigit()
                    if state.busyIDs.contains(device.id) {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(l.t("مسح البيانات", "Erase")) { state.pendingAction = .eraseSimulator(device) }
                            .controlSize(.small)
                            .disabled(!device.canErase)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }
}
