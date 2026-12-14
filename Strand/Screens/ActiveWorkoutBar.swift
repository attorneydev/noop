import SwiftUI
import StrandDesign

// Netto: the running manual workout, condensed to a bar above the tab bar (the LiftSessionBar pattern).
// Closing LiveWorkoutView never ends the session (only End does), so this is just the way back in:
// it reuses the Today indicator's route (`NavRouter.openActiveWorkout`) rather than owning a sheet.

struct ActiveWorkoutBar: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var router: NavRouter

    var body: some View {
        if let w = model.activeWorkout {
            Button { router.openActiveWorkout() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "figure.run")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(StrandPalette.effortColor)
                        .accessibilityHidden(true)
                    Text(w.sport)
                        .font(StrandFont.caption)
                        .foregroundStyle(StrandPalette.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    LiveBPMScope(bpm: model.liveBPM) {
                        if let bpm = model.bpm {
                            Text("\(bpm) bpm")
                                .font(StrandFont.footnote)
                                .foregroundStyle(StrandPalette.textSecondary)
                        }
                    }
                    // The 1 Hz clock lives in this TimelineView only.
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(ActiveWorkoutClock.clock(Int(w.elapsed())))
                            .font(StrandFont.bodyNumber).monospacedDigit()
                            .foregroundStyle(StrandPalette.effortColor)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: NoopVisualStyle.cardRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: NoopVisualStyle.cardRadius, style: .continuous).stroke(StrandPalette.effortColor.opacity(0.35), lineWidth: 1))
                .contentShape(RoundedRectangle(cornerRadius: NoopVisualStyle.cardRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open the active workout")
            .padding(.horizontal, 14)
            .padding(.bottom, NoopMetrics.tabBarClearance)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
