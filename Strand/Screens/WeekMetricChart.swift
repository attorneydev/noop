import SwiftUI
import Charts
import StrandDesign

/// A 7-day line card: title + chevron, circle markers with the value above each, "Thu 3" under each, and the
/// selected day's column on a light rounded rectangle. A missing day is a gap in the line, never a zero.
/// Reusable: the Charge page uses one per metric behind the score; a Sleep page can do the same.
struct WeekMetricChart: View {
    struct Point: Identifiable {
        let dayKey: String
        let value: Double?
        var id: String { dayKey }
    }

    let title: String
    let format: (Double) -> String
    let points: [Point]
    let selectedDayKey: String
    let tint: Color
    var onTap: (() -> Void)? = nil

    private static let parser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static func label(_ day: String) -> String {
        guard let d = parser.date(from: day) else { return day }
        return d.formatted(.dateTime.weekday(.abbreviated).day())
    }

    /// Contiguous runs of present days; each run is its own line series so a gap breaks the line.
    private var segment: [String: Int] {
        var out: [String: Int] = [:]
        var seg = 0
        var prevPresent = false
        for p in points {
            if p.value != nil {
                if !prevPresent && !out.isEmpty { seg += 1 }
                out[p.dayKey] = seg
                prevPresent = true
            } else { prevPresent = false }
        }
        return out
    }

    private var domain: ClosedRange<Double> {
        let v = points.compactMap(\.value)
        guard let lo = v.min(), let hi = v.max() else { return 0...1 }
        let pad = max((hi - lo) * 0.35, abs(hi) * 0.04, 0.5)
        return (lo - pad)...(hi + pad * 1.6)   // headroom for the value labels
    }

    var body: some View {
        Button { onTap?() } label: {
            VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                HStack {
                    Text(title.uppercased()).strandOverline()
                    Spacer(minLength: 8)
                    if onTap != nil {
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                }
                chart.frame(height: 132)
            }
            .padding(NoopMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(NoopPanelSurface(cornerRadius: NoopMetrics.cardRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(onTap == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(points.map { p in
            Self.label(p.dayKey) + " " + (p.value.map(format) ?? "-")
        }.joined(separator: ", "))
    }

    private var chart: some View {
        let seg = segment
        return Chart {
            if points.contains(where: { $0.dayKey == selectedDayKey }) {
                RectangleMark(x: .value("Day", selectedDayKey), yStart: .value("lo", domain.lowerBound),
                              yEnd: .value("hi", domain.upperBound), width: .ratio(0.9))
                    .foregroundStyle(StrandPalette.textTertiary.opacity(0.16))
                    .cornerRadius(10)
            }
            ForEach(points) { p in
                if let v = p.value, let s = seg[p.dayKey] {
                    LineMark(x: .value("Day", p.dayKey), y: .value("Value", v), series: .value("Run", s))
                        .foregroundStyle(tint.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 2))
                    PointMark(x: .value("Day", p.dayKey), y: .value("Value", v))
                        .symbolSize(p.dayKey == selectedDayKey ? 70 : 40)
                        .foregroundStyle(tint)
                        .annotation(position: .top, spacing: 4) {
                            Text(format(v)).font(StrandFont.captionNumber)
                                .foregroundStyle(p.dayKey == selectedDayKey ? StrandPalette.textPrimary : StrandPalette.textSecondary)
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                }
            }
        }
        .chartXScale(domain: points.map(\.dayKey))   // every day keeps its column, data or not
        .chartYScale(domain: domain)
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: points.map(\.dayKey)) { v in
                AxisValueLabel(centered: true) {
                    if let k = v.as(String.self) {
                        Text(Self.label(k)).font(StrandFont.caption)
                            .foregroundStyle(k == selectedDayKey ? StrandPalette.textPrimary : StrandPalette.textTertiary)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
            }
        }
    }
}
