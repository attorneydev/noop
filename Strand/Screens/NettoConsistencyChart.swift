import SwiftUI
import Charts
import StrandDesign

/// Netto: WHOOP-style sleep consistency under the sleep hero. One bar per wake day from bedtime to wake time over the
/// last 14 nights, dashed lines at the average bed and wake time, and the score as the headline. The bars are
/// `SleepModel.consistencyNights`, the same pairs the score is computed from.
struct NettoConsistencyChart: View {
    let nights: [(end: Int, bed: Double, wake: Double)]
    /// The Sleep tab's consistency % (imported figure when present, else the bed/wake-spread score).
    let scorePct: Double?

    /// Finger x (chart-local) while the user holds and drags; drives the crosshair and callout.
    @State private var hoverX: CGFloat?

    private struct Bar: Identifiable {
        let id: Int
        let day: Date
        let bed: Double
        let wake: Double
    }

    private static func centre(_ day: Date) -> Date {
        Calendar.current.startOfDay(for: day).addingTimeInterval(43_200)
    }

    private func clock(_ minutes: Double) -> String {
        let m = (Int(minutes.rounded()) % 1440 + 1440) % 1440
        let d = Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
        return AppClock.hourMinuteFormatter().string(from: d)
    }

    var body: some View {
        let data = nights.suffix(14).map {
            Bar(id: $0.end, day: Date(timeIntervalSince1970: TimeInterval($0.end)), bed: $0.bed, wake: $0.wake)
        }
        if data.count >= 3 {
            let meanBed = data.map { $0.bed }.reduce(0, +) / Double(data.count)
            let meanWake = data.map { $0.wake }.reduce(0, +) / Double(data.count)
            let lo = (data.map { $0.bed }.min() ?? meanBed) - 30
            let hi = (data.map { $0.wake }.max() ?? meanWake) + 30
            NoopCard(tint: StrandPalette.restColor) {
                VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Sleep consistency").strandOverline()
                            Text("Last 14 nights").font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                        }
                        Spacer()
                        if let scorePct {
                            Text("\(Int(scorePct.rounded()))%")
                                .font(StrandFont.number(26)).foregroundStyle(StrandPalette.textPrimary)
                        }
                    }
                    Chart {
                        ForEach(data) { b in
                            BarMark(x: .value("Night", b.day, unit: .day),
                                    yStart: .value("Bed", -b.bed), yEnd: .value("Wake", -b.wake))
                                .foregroundStyle(StrandPalette.restColor)
                        }
                        RuleMark(y: .value("Average bedtime", -meanBed))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(StrandPalette.textTertiary)
                        RuleMark(y: .value("Average wake time", -meanWake))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                    // Minutes are negated so bedtime plots at the top and wake at the bottom (time flows downward).
                    .chartYScale(domain: (-hi)...(-lo))
                    .chartYAxis {
                        AxisMarks(values: .stride(by: 120)) { v in
                            AxisGridLine()
                            AxisValueLabel {
                                if let m = v.as(Double.self) { Text(verbatim: clock(-m)) }
                            }
                        }
                    }
                    .chartOverlay { proxy in
                        GeometryReader { geo in
                            let plot = proxy.plotRectCompat(in: geo)
                            ZStack(alignment: .topLeading) {
                                // Bars are day-bucketed, so snap to the bucket centre the bar is drawn at.
                                if let hx = hoverX,
                                   let at: Date = proxy.value(atX: hx - plot.minX),
                                   let b = data.min(by: { abs(Self.centre($0.day).timeIntervalSince(at)) < abs(Self.centre($1.day).timeIntervalSince(at)) }),
                                   let px = proxy.position(forX: Self.centre(b.day)) {
                                    let cx = px + plot.minX
                                    CrosshairRule(x: cx, height: geo.size.height)
                                    PositionedTooltip(
                                        anchor: CGPoint(x: cx, y: plot.minY + 24),
                                        container: geo.size,
                                        tooltip: ChartTooltip(
                                            value: "\(clock(b.bed)) – \(clock(b.wake))",
                                            label: b.day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)),
                                            accent: StrandPalette.restColor
                                        )
                                    )
                                }
                            }
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                            .contentShape(Rectangle())
                            .chartTouchScrub { hoverX = $0?.x }
                        }
                    }
                    .frame(height: 160)
                    Text("Avg bed \(clock(meanBed)) · avg wake \(clock(meanWake))")
                        .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                }
            }
        }
    }
}
