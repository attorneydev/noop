import Foundation
import SwiftUI
import StrandDesign
import WhoopStore

/// Post-workout confirmation driven by the real save outcome: shows the saved summary, a retry on
/// failure, or the reason a finished session was not kept. No auto-dismiss — the caller owns Done.
struct WorkoutSavedView: View {
    let outcome: WorkoutSaveOutcome
    let onViewDetails: (WorkoutRow) -> Void
    let onDone: () -> Void
    let onRetry: () -> Void

    @AppStorage(UnitPrefs.effortScaleKey) private var effortScaleRaw = EffortScale.hundred.rawValue
    @AppStorage(UnitPrefs.systemKey) private var unitSystemRaw = UnitSystem.metric.rawValue
    @AppStorage(UnitPrefs.distanceSystemKey) private var distanceSystemRaw = ""

    private var effortScale: EffortScale { UnitPrefs.resolveEffortScale(effortScaleRaw) }
    private var distanceUnitSystem: UnitSystem {
        UnitPrefs.resolveDistance(system: UnitSystem(rawValue: unitSystemRaw) ?? .metric,
                                  override: distanceSystemRaw)
    }
    private var row: WorkoutRow? {
        switch outcome {
        case .saved(let row), .failed(let row): return row
        case .saving, .notSaved: return nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: NoopMetrics.sectionSpacing) {
                statusBlock
                if let row {
                    sportHeader(row)
                    timeHero(row)
                    tiles(row)
                    if (row.distanceM ?? 0) > 0 { distanceCard(row) }
                    heartRateCard(row)
                    Text("Energy estimates may update after your strap syncs.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actions
            }
            .screenPadding()
            .padding(.vertical, NoopMetrics.space6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background {
            ScenicHeroBackground(domain: .effort)
                .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var statusBlock: some View {
        switch outcome {
        case .saved:
            HStack(spacing: NoopMetrics.space2) {
                Image(systemName: "checkmark.circle.fill")
                    .font(StrandFont.title2)
                    .foregroundStyle(StrandPalette.accent)
                Text("Workout saved")
                    .font(StrandFont.title2)
                    .foregroundStyle(StrandPalette.textPrimary)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        case .saving:
            HStack(spacing: NoopMetrics.space2) {
                ProgressView()
                    .tint(StrandPalette.accent)
                Text("Saving…")
                    .font(StrandFont.title2)
                    .foregroundStyle(StrandPalette.textPrimary)
                Spacer(minLength: 0)
            }
        case .failed:
            VStack(alignment: .leading, spacing: NoopMetrics.space3) {
                HStack(spacing: NoopMetrics.space2) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(StrandFont.title2)
                        .foregroundStyle(StrandPalette.statusCritical)
                    Text("Couldn't save")
                        .font(StrandFont.title2)
                        .foregroundStyle(StrandPalette.textPrimary)
                    Spacer(minLength: 0)
                }
                NoopButton("Retry", kind: .primary, fullWidth: true, action: onRetry)
            }
        case .notSaved(let reason):
            HStack(alignment: .top, spacing: NoopMetrics.space2) {
                Image(systemName: "info.circle")
                    .font(StrandFont.title2)
                    .foregroundStyle(StrandPalette.textSecondary)
                Text(reasonMessage(reason))
                    .font(StrandFont.subhead)
                    .foregroundStyle(StrandPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }

    private func reasonMessage(_ reason: NotSavedReason) -> LocalizedStringKey {
        switch reason {
        case .tooShort: return "Shorter than a minute, so it wasn't saved."
        case .noData: return "No heart rate or route was captured, so it wasn't saved."
        }
    }

    private func sportHeader(_ row: WorkoutRow) -> some View {
        HStack(spacing: NoopMetrics.space2) {
            WorkoutTypeIcon(workoutType: row.sport, size: 26, color: StrandPalette.textPrimary)
            Text(verbatim: row.sport)
                .font(StrandFont.title2)
                .foregroundStyle(StrandPalette.textPrimary)
            Spacer(minLength: 0)
        }
    }

    private func timeHero(_ row: WorkoutRow) -> some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space1) {
            Text("ACTIVE TIME")
                .font(StrandFont.overline).tracking(StrandFont.overlineTracking)
                .foregroundStyle(StrandPalette.textSecondary)
            Text(ActiveWorkoutClock.clock(Int(row.durationS ?? 0)))
                .font(StrandFont.number(72))
                .monospacedDigit()
                .foregroundStyle(StrandPalette.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.5)
        }
    }

    private func tiles(_ row: WorkoutRow) -> some View {
        NoopCard(padding: NoopMetrics.cardInnerPadding) {
            HStack(alignment: .top, spacing: 0) {
                metricTile("ACTIVE KCAL", systemImage: "flame.fill", tint: StrandPalette.metricAmber,
                           value: energyText(row), caption: nil)
                verticalDivider
                metricTile("EFFORT", systemImage: "bolt.fill", tint: StrandPalette.effortColor,
                           value: effortText(row), caption: effortCaption(row))
            }
        }
    }

    private func metricTile(_ title: LocalizedStringKey, systemImage: String, tint: Color,
                            value: String, caption: String?) -> some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space1) {
            HStack(spacing: NoopMetrics.space1) {
                Image(systemName: systemImage)
                    .font(StrandFont.caption)
                    .foregroundStyle(tint)
                Text(title)
                    .font(StrandFont.overline).tracking(StrandFont.overlineTracking)
                    .foregroundStyle(StrandPalette.textSecondary)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            Text(value)
                .font(StrandFont.number(28))
                .foregroundStyle(StrandPalette.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.6)
            if let caption {
                Text(caption)
                    .font(StrandFont.caption)
                    .foregroundStyle(StrandPalette.textSecondary)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func distanceCard(_ row: WorkoutRow) -> some View {
        NoopCard(padding: NoopMetrics.cardInnerPadding) {
            HStack(alignment: .top, spacing: 0) {
                plainStat("DISTANCE",
                          value: UnitFormatter.distanceFromMeters(row.distanceM ?? 0,
                                                                  system: distanceUnitSystem))
                verticalDivider
                plainStat("AVG PACE", value: paceText(row))
            }
        }
    }

    private func heartRateCard(_ row: WorkoutRow) -> some View {
        NoopCard(padding: NoopMetrics.cardInnerPadding) {
            HStack(alignment: .top, spacing: 0) {
                plainStat("AVG", value: row.avgHr.map { "\($0)" } ?? "—", caption: "bpm")
                verticalDivider
                plainStat("PEAK", value: row.maxHr.map { "\($0)" } ?? "—", caption: "bpm")
            }
        }
    }

    private func plainStat(_ title: LocalizedStringKey, value: String, caption: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: NoopMetrics.space1) {
            Text(title)
                .font(StrandFont.overline).tracking(StrandFont.overlineTracking)
                .foregroundStyle(StrandPalette.textSecondary)
            Text(value)
                .font(StrandFont.number(28))
                .foregroundStyle(StrandPalette.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.5)
            if let caption {
                Text(caption)
                    .font(StrandFont.caption)
                    .foregroundStyle(StrandPalette.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var verticalDivider: some View {
        Rectangle()
            .fill(StrandPalette.hairline)
            .frame(width: 1, height: 64)
            .padding(.horizontal, NoopMetrics.space3)
    }

    @ViewBuilder private var actions: some View {
        VStack(spacing: NoopMetrics.space3) {
            if case .saved(let row) = outcome {
                NoopButton("View details", kind: .primary, fullWidth: true) {
                    onViewDetails(row)
                }
            }
            NoopButton("Done", kind: .tertiary, fullWidth: true, action: onDone)
        }
    }

    private static let intFmt: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f
    }()

    private func energyText(_ row: WorkoutRow) -> String {
        guard let kcal = row.energyKcal else { return "—" }
        let rounded = Int(kcal.rounded())
        return Self.intFmt.string(from: NSNumber(value: rounded)) ?? "\(rounded)"
    }

    private func effortText(_ row: WorkoutRow) -> String {
        guard let strain = row.strain else { return "—" }
        return UnitFormatter.effortDisplay(strain, scale: effortScale)
    }

    private func effortCaption(_ row: WorkoutRow) -> String {
        let scaleMax = UnitFormatter.effortScaleMax(effortScale)
        guard let strain = row.strain else { return String(localized: "of \(scaleMax)") }
        let maxValue = effortScale == .whoop ? 21.0 : 100.0
        let display = UnitFormatter.effortValue(strain, scale: effortScale)
        let fraction = min(max(display / maxValue, 0), 1)
        let state = StrainGauge.stateLabel(forFraction: fraction)
        return "\(state) · \(String(localized: "of \(scaleMax)"))"
    }

    private func paceText(_ row: WorkoutRow) -> String {
        let secPerKm = RouteMath.paceSecPerKm(meters: row.distanceM ?? 0, seconds: row.durationS ?? 0)
        return UnitFormatter.paceFromSecPerKm(secPerKm, system: distanceUnitSystem)
    }
}
