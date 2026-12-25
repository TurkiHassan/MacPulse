import SwiftUI

/// What is using memory right now, and how to stop it.
struct NowView: View {
    @ObservedObject var state: AppState
    private var l: L10n { state.l10n }

    private var segments: [BarSegment] {
        let s = state.snapshot
        return [
            BarSegment(id: "apps", name: l.t("التطبيقات", "Apps"), bytes: s.appRAMBytes, color: Palette.blue),
            BarSegment(id: "wired", name: l.t("النظام", "System"), bytes: s.wiredRAMBytes, color: Palette.orange),
            BarSegment(id: "compressed", name: l.t("مضغوطة", "Compressed"), bytes: s.compressedRAMBytes, color: Palette.aqua),
            BarSegment(id: "free", name: l.t("متاحة", "Available"), bytes: s.totalRAMBytes > s.usedRAMBytes ? s.totalRAMBytes - s.usedRAMBytes : 0, color: .clear, isFree: true)
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Headline(
                        value: l.bytes(state.snapshot.usedRAMBytes),
                        caption: l.t("مستخدمة من \(l.bytes(state.snapshot.totalRAMBytes))", "used of \(l.bytes(state.snapshot.totalRAMBytes))")
                    )
                    Spacer()
                    if state.snapshot.swapUsedBytes > 0 {
                        Text("Swap \(l.bytes(state.snapshot.swapUsedBytes))")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .help(l.t("ذاكرة نقلها macOS إلى القرص لأن الرام لم تكفِ", "Memory macOS moved to disk because RAM ran short"))
                    }
                }
                SegmentBar(segments: segments, l: l)
                TrendLine(points: state.history, l: l)
            }

            VStack(alignment: .leading, spacing: 4) {
                SectionHeader(title: l.t("من يستهلك الذاكرة", "What is using memory"), detail: mcpSummary)
                if state.consumers.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                } else {
                    let largest = state.consumers.first?.memoryMB ?? 1
                    ForEach(state.consumers.prefix(14)) { consumer in
                        ConsumerRow(state: state, consumer: consumer, fraction: consumer.memoryMB / max(1, largest))
                    }
                }
            }
        }
    }

    private var mcpSummary: String? {
        guard let audit = state.processAudit, audit.totalMCPServerCount > 0 else { return nil }
        return "\(l.servers(audit.totalMCPServerCount, of: "MCP")) · \(l.mb(audit.totalMCPMemoryMB))"
    }
}

private struct ConsumerRow: View {
    @ObservedObject var state: AppState
    let consumer: MemoryConsumer
    let fraction: Double
    private var l: L10n { state.l10n }

    private var isMCP: Bool {
        if case .mcp = consumer.kind { return true }
        return false
    }

    private var detail: String {
        switch consumer.kind {
        case .app(let app): return l.processes(app.processCount)
        case .mcp(let group): return "\(l.servers(group.serverCount)) · \(group.clients.map { $0 == "Other" ? l.t("مصدر غير معروف", "Unknown source") : $0 }.joined(separator: " · "))"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(consumer.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    if isMCP {
                        Text("MCP")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .background(Palette.track, in: RoundedRectangle(cornerRadius: 4))
                    }
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(l.mb(consumer.memoryMB)).font(.system(size: 13)).monospacedDigit()
                }
                Meter(fraction: fraction)
            }
            Group {
                if state.busyIDs.contains(consumer.id) {
                    ProgressView().controlSize(.small)
                } else if consumer.canStop {
                    IconButton(icon: isMCP ? "stop.circle" : "xmark.circle", label: isMCP
                        ? l.t("إيقاف \(consumer.name)", "Stop \(consumer.name)")
                        : l.t("إغلاق \(consumer.name)", "Quit \(consumer.name)")) {
                        switch consumer.kind {
                        case .app(let app): state.pendingAction = .quitApp(app)
                        case .mcp(let group): state.pendingAction = .stopMCP(group)
                        }
                    }
                } else {
                    Color.clear.frame(height: 1)
                }
            }
            .frame(width: 26)
        }
        .padding(.vertical, 6)
    }
}
