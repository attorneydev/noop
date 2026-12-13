import SwiftUI
import Charts
import StrandDesign
import WhoopStore

/// Netto: WHOOP-style sleep consistency under the sleep hero. One bar per night from bedtime to wake time, dashed
/// lines at the average bed and wake time, a 7/14/30-night picker, and the score as the headline. Bars come from
/// `SleepModel.consistencyNights`, the same pairs the score is computed from.
struct NettoConsistencyChart: View {
    let sleeps: [CachedSleepSession]
    /// The Sleep tab's consistency % (imported figure when present, else the bed/wake-spread score).
    let scorePct: Double?
    @State private var window = 14

    private struct Bar: Identifiable {
        let id: Int
        let day: Date
        let bed: Double
        let wake: Double
    }

    private var bars: [Bar] {
        let nights = SleepModel.consistencyNights(sleeps: sleeps.sorted { $0.effectiveStartTs < $1.effectiveStartTs })
        return nights.suffix(window).map { Bar(id: $0.start, day: Date(timeIntervalSince1970: TimeInterval($0.start)), bed: $0.bed, wake: $0.wake) }
    }

    private func clock(_ minutes: Double) -> String {
        let m = (Int(minutes.rounded()) % 1440 + 1440) % 1440
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    var body: some View {
        let data = bars
        if data.count >= 3 {
            let meanBed = data.map(\.bed).reduce(0, +) / Double(data.count)
            let meanWake = data.map(\.wake).reduce(0, +) / Double(data.count)
            NoopCard(tint: StrandPalette.restColor) {
                VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Sleep consistency").strandOverline()
                        Spacer()
                        if let scorePct {
                            Text("\(Int(scorePct.rounded()))%")
                                .font(StrandFont.number(26)).foregroundStyle(StrandPalette.textPrimary)
                        }
                    }
                    Picker("Nights", selection: $window) {
                        Text(verbatim: "7").tag(7)
                        Text(verbatim: "14").tag(14)
                        Text(verbatim: "30").tag(30)
                    }
                    .pickerStyle(.segmented)
                    Chart {
                        ForEach(data) { b in
                            BarMark(x: .value("Night", b.day, unit: .day),
                                    yStart: .value("Bed", b.bed), yEnd: .value("Wake", b.wake))
                                .foregroundStyle(StrandPalette.restColor)
                        }
                        RuleMark(y: .value("Average bedtime", meanBed))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(StrandPalette.textTertiary)
                        RuleMark(y: .value("Average wake time", meanWake))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                    .chartYAxis {
                        AxisMarks { v in
                            AxisGridLine()
                            AxisValueLabel {
                                if let m = v.as(Double.self) { Text(clock(m)) }
                            }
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
