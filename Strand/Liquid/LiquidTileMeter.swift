import SwiftUI
import StrandDesign

/// The number and the bar of a Key Metrics score tile (Charge, Effort, Rest), driven by ONE animated value so the
/// fill and the digits cannot drift apart. The parent sets `shown` under `StrandMotion.drawIn`, the same curve the
/// hero gauges roll with; the first appearance starts at 0, and Reduce Motion (or Low Power) snaps.
struct LiquidTileMeter: View {
    /// The value to show on a 0...`scale` bar; nil reads as a dash and an empty bar, with no animation.
    let target: Double?
    var scale: Double = 100
    let tint: Color
    /// Formats the (interpolated) value, so Effort goes through `effortText` like every other Effort readout.
    let format: (Double) -> String
    let dash: String

    @State private var shown: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var motion = NoopMotionState.shared

    var body: some View {
        MeterBody(shown: shown, hasValue: target != nil, scale: scale, tint: tint, format: format, dash: dash)
            .onAppear { roll(to: target) }
            .onChangeCompat(of: target) { roll(to: $0) }
    }

    private func roll(to value: Double?) {
        guard let value, !motion.poseStill(reduceMotion) else {
            var tx = Transaction(); tx.disablesAnimations = true
            withTransaction(tx) { shown = value ?? 0 }
            return
        }
        withAnimation(StrandMotion.drawIn) { shown = value }
    }

    private struct MeterBody: View, Animatable {
        var shown: Double
        let hasValue: Bool
        let scale: Double
        let tint: Color
        let format: (Double) -> String
        let dash: String

        var animatableData: Double {
            get { shown }
            set { shown = newValue }
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: hasValue ? format(shown) : dash)
                    .font(StrandFont.number(24))
                    .foregroundStyle(StrandPalette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                LiquidTube(frac: hasValue ? max(0, min(1, shown / scale)) : 0, tint: tint, height: 9, animated: false,
                           showsHighlight: false, usesCleanFill: true)
            }
        }
    }
}
