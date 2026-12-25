import SwiftUI
import AppKit

/// Colours checked for contrast and colour-vision separation on light and dark surfaces, in this order.
enum Palette {
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }

    static let blue = dynamic(0x257DE0, 0x338CED)
    static let orange = dynamic(0xF47230, 0xE76624)
    static let aqua = dynamic(0x00B894, 0x00A888)
    static let yellow = dynamic(0xF2A600, 0xD28E05)
    static let magenta = dynamic(0xEE7FAC, 0xE24D8B)
    static let neutral = dynamic(0x8A8A8E, 0x7C7C80)
    static let track = Color.primary.opacity(0.09)
    static let hairline = Color.primary.opacity(0.10)

    static let good = dynamic(0x0AAC23, 0x0AAC23)
    static let warning = dynamic(0xFBB315, 0xFBB315)
    static let critical = dynamic(0xDC3C3D, 0xDC3C3D)

    static func category(_ category: DiskCategory) -> Color {
        switch category {
        case .projects: return blue
        case .apps: return orange
        case .xcode: return aqua
        case .caches: return yellow
        case .aiTools: return magenta
        }
    }

    static func verdict(_ level: Verdict.Level) -> (color: Color, icon: String) {
        switch level {
        case .good: return (good, "checkmark.circle.fill")
        case .warning: return (warning, "exclamationmark.triangle.fill")
        case .critical: return (critical, "exclamationmark.octagon.fill")
        }
    }
}

// MARK: - Part-to-whole bar

struct BarSegment: Identifiable {
    let id: String
    let name: String
    let bytes: UInt64
    let color: Color
    var labelColor: Color = .white
    /// Free space is the empty part of the bar, so it is drawn as track.
    var isFree = false
}

struct SegmentBar: View {
    let segments: [BarSegment]
    let l: L10n

    private static let labelFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    private static let gap: CGFloat = 2

    private var shown: [BarSegment] { segments.filter { $0.bytes > 0 } }
    /// Four parts fit on one legend row; more need two columns wide enough for a name and an amount.
    private var columns: Int { shown.count <= 4 ? 4 : 2 }
    private var total: Double { max(1, shown.reduce(0) { $0 + Double($1.bytes) }) }

    private func width(_ segment: BarSegment, in available: CGFloat) -> CGFloat {
        let usable = available - Self.gap * CGFloat(max(0, shown.count - 1))
        return max(2, usable * CGFloat(Double(segment.bytes) / total))
    }

    private func fits(_ segment: BarSegment, in available: CGFloat) -> Bool {
        let text = l.bytes(segment.bytes) as NSString
        return text.size(withAttributes: [.font: Self.labelFont]).width + 14 <= width(segment, in: available)
    }

    var body: some View {
        GeometryReader { geo in
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: Self.gap) {
                    ForEach(shown) { segment in
                        RoundedRectangle(cornerRadius: 4)
                            .fill(segment.isFree ? Palette.track : segment.color)
                            .overlay(alignment: .leading) {
                                if fits(segment, in: geo.size.width) {
                                    Text(l.bytes(segment.bytes))
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(segment.isFree ? Color.primary : segment.labelColor)
                                        .padding(.horizontal, 7)
                                }
                            }
                            .frame(width: width(segment, in: geo.size.width), height: 28)
                            .help(description(segment))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(description(segment))
                    }
                }
                legend(available: geo.size.width)
            }
        }
        .frame(height: 28 + 8 + CGFloat((shown.count + columns - 1) / columns) * 17)
    }

    private func description(_ segment: BarSegment) -> String {
        "\(segment.name): \(l.bytes(segment.bytes)) (\(Int((Double(segment.bytes) / total * 100).rounded()))%)"
    }

    private func legend(available: CGFloat) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .leading), count: columns), alignment: .leading, spacing: 4) {
            ForEach(shown) { segment in
                HStack(spacing: 5) {
                    Circle()
                        .fill(segment.isFree ? Palette.track : segment.color)
                        .overlay(Circle().strokeBorder(Palette.hairline))
                        .frame(width: 8, height: 8)
                    // The amount appears here only when its block is too narrow to hold it
                    Text(fits(segment, in: available) ? segment.name : "\(segment.name) \(l.bytes(segment.bytes))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Trend

struct TrendLine: View {
    let points: [UsagePoint]
    let l: L10n
    @State private var hovered: Int?

    private let window: TimeInterval = 20 * 60

    private func position(_ point: UsagePoint, in size: CGSize) -> CGPoint {
        let end = points.last?.date ?? Date()
        let x = 1 - end.timeIntervalSince(point.date) / window
        return CGPoint(x: size.width * x, y: size.height * (1 - point.ramPercent))
    }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let spots = points.map { position($0, in: geo.size) }
                ZStack(alignment: .topLeading) {
                    Rectangle().fill(Palette.hairline).frame(height: 1).offset(y: geo.size.height)
                    if spots.count > 1 {
                        Path { path in
                            path.addLines(spots)
                            path.addLine(to: CGPoint(x: spots[spots.count - 1].x, y: geo.size.height))
                            path.addLine(to: CGPoint(x: spots[0].x, y: geo.size.height))
                            path.closeSubpath()
                        }
                        .fill(Palette.blue.opacity(0.12))
                        Path { $0.addLines(spots) }
                            .stroke(Palette.blue, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    }
                    if let hovered, spots.indices.contains(hovered) {
                        Rectangle().fill(Color.secondary.opacity(0.5)).frame(width: 1).offset(x: spots[hovered].x)
                    }
                    if let spot = hovered.flatMap({ spots.indices.contains($0) ? spots[$0] : nil }) ?? spots.last {
                        Circle()
                            .fill(Palette.blue)
                            .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                            .frame(width: 9, height: 9)
                            .position(x: min(spot.x, geo.size.width - 4), y: spot.y)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        hovered = spots.indices.min { abs(spots[$0].x - location.x) < abs(spots[$1].x - location.x) }
                    case .ended:
                        hovered = nil
                    }
                }
            }
            .frame(height: 40)

            HStack {
                Text(l.t("قبل 20 دقيقة", "20 min ago"))
                Spacer()
                if let point = hovered.flatMap({ points.indices.contains($0) ? points[$0] : nil }) {
                    Text("\(point.date.formatted(date: .omitted, time: .shortened)) · \(Int((point.ramPercent * 100).rounded()))%")
                        .foregroundStyle(.primary)
                    Spacer()
                }
                Text(l.t("الآن", "Now"))
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        // Time runs left to right in both languages, as on Activity Monitor
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(l.t("استخدام الذاكرة في آخر 20 دقيقة", "Memory use over the last 20 minutes"))
        .accessibilityValue(points.last.map { "\(Int(($0.ramPercent * 100).rounded()))%" } ?? "")
    }
}

// MARK: - Shared pieces

struct Meter: View {
    let fraction: Double
    var color: Color = Palette.blue

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                Capsule().fill(color).frame(width: max(4, geo.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

struct SectionHeader: View {
    let title: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Spacer()
            if let detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// The one large number each data tab opens with.
struct Headline: View {
    let value: String
    let caption: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(value).font(.system(size: 30, weight: .semibold))
            Text(caption).font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

struct IconButton: View {
    let icon: String
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering ? Color.primary : Color.secondary)
                .frame(width: 26, height: 24)
                .background(Color.primary.opacity(hovering ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}
