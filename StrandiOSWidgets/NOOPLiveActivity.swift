import WidgetKit
import SwiftUI
import ActivityKit
import StrandDesign

/// Live Activity for an active live-HR session — shown on the Lock Screen and in the Dynamic Island.
///
/// The banner is a grid of equal-width slots (`LiveBannerGrid`) the app chose and formatted (`ContentState.slots`).
/// No labels and no units: an icon or a ring says what a number is, so every column lines up.
struct NOOPLiveActivity: Widget {
    typealias Slot = NOOPActivityAttributes.ContentState.Slot

    /// The heart rate to draw: none once iOS has marked the banner stale. Each push is fresh for `staleAfter`
    /// (`LiveHRBannerPushPolicy`, 30 s in a workout, 120 s otherwise) and NOOP re-pushes a steady number well inside
    /// that, so a stale banner means the readings stopped — the strap off the wrist, or out of reach — even while NOOP
    /// itself is asleep and cannot say so: iOS redraws the banner at the stale date on its own.
    static func shownBpm(_ context: ActivityViewContext<NOOPActivityAttributes>) -> Int? {
        context.isStale ? nil : context.state.bpm
    }

    /// The slots to draw: the app's, or — for a banner an older build started — the legacy fields in one row.
    /// A stale banner blanks the heart-rate slot.
    static func slots(_ context: ActivityViewContext<NOOPActivityAttributes>) -> [Slot] {
        let state = context.state
        var slots = state.slots ?? legacySlots(state)
        if context.isStale, let i = slots.firstIndex(where: { $0.id == "bpm" }) { slots[i].value = "–" }
        return slots
    }

    static func legacySlots(_ s: NOOPActivityAttributes.ContentState) -> [Slot] {
        var out = [Slot(id: "bpm", symbol: "heart.fill", value: s.bpm.map(String.init) ?? "–", tint: "critical",
                        ring: nil, label: "Heart rate")]
        if let r = s.recovery {
            out.append(Slot(id: "charge", symbol: nil, value: "\(r)", tint: "charge", ring: Double(r) / 100, label: "Charge"))
        }
        if let e = s.effortText ?? s.effort.map(String.init) {
            out.append(Slot(id: "effort", symbol: nil, value: e, tint: "effort", ring: s.effort.map { Double($0) / 100 },
                            label: "Effort"))
        }
        if let n = s.netEnergy {
            out.append(Slot(id: "netEnergy", symbol: "plusminus.circle.fill", value: n,
                            tint: s.netEnergySurplus == true ? "critical" : "positive", ring: nil, label: "Net energy"))
        }
        return out
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NOOPActivityAttributes.self) { context in
            LiveBannerGrid(slots: Self.slots(context), rows: context.state.rows ?? 1)
                .activityBackgroundTint(StrandPalette.surfaceBase)
                .activitySystemActionForegroundColor(StrandPalette.textPrimary)
        } dynamicIsland: { context in
            let bpm = Self.shownBpm(context)
            return DynamicIsland {
                // The same grid as the Lock Screen; leading / trailing / centre stay empty, since anything beside the
                // camera would repeat a number already on the grid and cannot share its columns.
                DynamicIslandExpandedRegion(.bottom) {
                    LiveBannerGrid(slots: Self.slots(context), rows: context.state.rows ?? 1)
                }
            } compactLeading: {
                Image(systemName: "heart.fill").font(.system(size: 14))
                    .foregroundStyle(StrandPalette.statusCritical)
            } compactTrailing: {
                // The hidden "000" fixes the width for three digits, so the island does not resize between 99 and 100.
                Text("000").hidden().overlay(alignment: .trailing) { Text(bpm.map(String.init) ?? "–") }
                    .font(StrandFont.number(15))
            } minimal: {
                if let bpm {
                    Text("\(bpm)").font(StrandFont.number(13)).foregroundStyle(StrandPalette.statusCritical)
                } else {
                    Image(systemName: "heart.fill").foregroundStyle(StrandPalette.statusCritical)
                }
            }
        }
    }
}

/// Token name (`NOOPActivityAttributes.ContentState.Slot.tint`) to colour. An unknown name draws as primary text.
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
private struct LiveBannerGrid: View {
    let slots: [NOOPLiveActivity.Slot]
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
private struct LiveBannerSlotView: View {
    let slot: NOOPLiveActivity.Slot

    private var tint: Color { slotColor(slot.tint) }
    /// Net energy carries its tint on the number too (deficit green, surplus red), with the sign printed.
    private var valueColor: Color { slot.id.hasPrefix("netEnergy") ? tint : StrandPalette.textPrimary }
    private var unknown: Bool { slot.value == "–" }

    var body: some View {
        Group {
            if let ring = slot.ring {
                WidgetScoreRing(text: unknown ? nil : slot.value, fraction: unknown ? nil : ring, label: nil,
                                color: tint, diameter: 40, lineWidth: 3.5, labelFont: .caption2, accessibilityOutOf: 100)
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
