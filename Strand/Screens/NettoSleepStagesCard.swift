import SwiftUI
import StrandDesign
import StrandAnalytics

/// Netto: WHOOP-style stage rows for the sleep detail. One `TypicalRangeRow` per stage (bar = share of time in
/// bed, hatch = your 30-day p25-p75), then deep + REM against its 30-day typical. Stage figures are on-device
/// estimates, so the card says so and stays neutral (no red/green on the comparison).
struct NettoSleepStagesCard: View {
    let stages: Stages
    /// SleepView's `stageTypical` (30 days, p25-p75 in minutes, nil below 5 nights).
    let typical: (SleepStage?) -> (lo: Double, hi: Double, mean: Double)?
    /// SleepView's `restorativeTypical()` (30-day mean of deep + REM minutes).
    let restorativeTypical: Double?

    private func hm(_ minutes: Double) -> String {
        let m = Swift.max(0, Int(minutes.rounded()))
        return String(format: "%d:%02d", m / 60, m % 60)
    }

    var body: some View {
        let total = stages.total
        let pct = StagePercentages.wholePercentages([stages.awake, stages.light, stages.deep, stages.rem]) ?? [0, 0, 0, 0]
        NoopCard(tint: StrandPalette.restColor) {
            VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                HStack {
                    Text("Duration").strandOverline()
                    Text(hm(total)).font(StrandFont.bodyNumber).foregroundStyle(StrandPalette.textPrimary)
                    Spacer()
                    DiagonalHatch(spacing: 4)
                        .stroke(StrandPalette.textTertiary.opacity(0.55), lineWidth: 1)
                        .frame(width: 16, height: 10)
                        .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                        .accessibilityHidden(true)
                    Text("Typical range").font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
                }
                if total > 0 {
                    row(.awake, label: String(localized: "Awake"), minutes: stages.awake, percent: pct[0], total: total)
                    row(.light, label: String(localized: "Light"), minutes: stages.light, percent: pct[1], total: total)
                    row(.deep, label: String(localized: "SWS (Deep)"), minutes: stages.deep, percent: pct[2], total: total)
                    row(.rem, label: "REM", minutes: stages.rem, percent: pct[3], total: total)
                    restorative
                }
                Text("stages approximate (on-device)")
                    .font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
            }
        }
    }

    private func row(_ stage: SleepStage, label: String, minutes: Double, percent: Int, total: Double) -> some View {
        let t: ClosedRange<Double>? = typical(stage).map {
            let lo = Swift.min(1, Swift.max(0, $0.lo / total)), hi = Swift.min(1, Swift.max(0, $0.hi / total))
            return lo...Swift.max(lo, hi)
        }
        return TypicalRangeRow(label: label, valueText: "\(percent)%", trailingText: hm(minutes),
                               value: minutes / total, typical: t,
                               color: StrandPalette.sleepStageColor(stage), labelWidth: 132)
    }

    @ViewBuilder private var restorative: some View {
        let mins = stages.deep + stages.rem
        HStack(alignment: .firstTextBaseline) {
            Text("Restorative sleep").strandOverline()
            Text("estimate").font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
            Spacer()
            if let typ = restorativeTypical {
                Image(systemName: mins >= typ ? "arrow.up" : "arrow.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(StrandPalette.textSecondary)
                    .accessibilityHidden(true)
            }
            Text(hm(mins)).font(StrandFont.bodyNumber).foregroundStyle(StrandPalette.textPrimary)
            if let typ = restorativeTypical {
                Text(hm(typ)).font(StrandFont.footnote).foregroundStyle(StrandPalette.textTertiary)
            }
        }
    }
}
