#if os(iOS)
import SwiftUI
import StrandDesign

// The Live HR banner's grid, compiled into the app AND the widget extension: the Lock Screen / Dynamic Island draw it
// from the pushed slots, and the layout editor's preview draws the very same view, so the two cannot diverge.

typealias LiveBannerSlotState = NOOPActivityAttributes.ContentState.Slot

/// Token name (`LiveBannerSlotState.tint`) to colour. An unknown name draws as primary text.
private func slotColor(_ name: String) -> Color {
    switch name {
    case "critical": return StrandPalette.statusCritical
    case "positive": return StrandPalette.statusPositive
    case "charge": return StrandPalette.chargeColor
    case "effort": return StrandPalette.effortColor
    case "rest": return StrandPalette.restColor
    case "cyan": return StrandPalette.metricCyan
    case "amber": return StrandPalette.metricAmber
    case "rose": return StrandPalette.metricRose
    case "accent": return StrandPalette.accent
    default: return StrandPalette.textPrimary
    }
}

/// One row (up to 5 slots) or two rows on a fixed 4-column grid, so the second row's columns sit under the first's.
struct LiveBannerGrid: View {
    let slots: [LiveBannerSlotState]
    let rows: Int

    var body: some View {
        Group {
            if rows == 2 {
                VStack(spacing: 12) {
                    ForEach(Array(stride(from: 0, to: max(slots.count, 1), by: 4)), id: \.self) { start in
                        HStack(spacing: 0) {
                            ForEach(0..<4, id: \.self) { col in
                                if start + col < slots.count {
                                    LiveBannerSlotView(slot: slots[start + col])
                                } else {
                                    Color.clear.frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
                                }
                            }
                        }
                    }
                }
            } else {
                HStack(spacing: 0) {
                    ForEach(slots, id: \.id) { LiveBannerSlotView(slot: $0) }
                }
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// One cell: a 20 pt icon over a 20 pt value line, or a 40 pt ring with the value inside. Fixed frames give every
/// icon cell the same glyph centre and value baseline; the column is a share of the width, never the text's own.
struct LiveBannerSlotView: View {
    let slot: LiveBannerSlotState

    private var tint: Color { slotColor(slot.tint) }
    /// Net energy carries its tint on the number too (deficit green, surplus red), with the sign printed.
    private var valueColor: Color { slot.id.hasPrefix("netEnergy") ? tint : StrandPalette.textPrimary }
    private var unknown: Bool { slot.value == "–" }

    var body: some View {
        Group {
            if let ring = slot.ring {
                LiveBannerRing(text: unknown ? nil : slot.value, fraction: unknown ? nil : ring, color: tint)
            } else {
                VStack(spacing: 4) {
                    Image(systemName: slot.symbol ?? "questionmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 20, height: 20)
                    Text(slot.value)
                        .font(StrandFont.number(17))
                        .foregroundStyle(unknown ? StrandPalette.textSecondary : valueColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(height: 20)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(slot.label))
    }
}

/// The banner's 40 pt ring: no draw-in animation (a WidgetKit view may never get `onAppear`), nil fraction = empty track.
private struct LiveBannerRing: View {
    let text: String?
    let fraction: Double?
    let color: Color
    private let diameter: CGFloat = 40
    private let lineWidth: CGFloat = 3.5

    var body: some View {
        ZStack {
            Circle().stroke(StrandPalette.textPrimary.opacity(0.10),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            if let fraction {
                Circle()
                    // A genuine zero still draws a round-cap bead so scored-0 reads as data, not absence.
                    .trim(from: 0, to: max(0.0001, CGFloat(min(max(fraction, 0), 1))))
                    .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Text(text ?? "–")
                .font(StrandFont.rounded(diameter * 0.34, weight: .bold))
                .foregroundStyle(text == nil ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, lineWidth + 2)
        }
        .frame(width: diameter, height: diameter)
    }
}
#endif
