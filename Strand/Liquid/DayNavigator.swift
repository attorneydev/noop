import SwiftUI
import StrandDesign

/// Day navigation shared by Liquid Today and the Charge page: chevron (older) · tappable date with the
/// calendar popover · chevron (newer). `offset` 0 = today's logical day; `maxOffset` = the earliest day.
struct DayNavigator: View {
    @Binding var offset: Int
    let maxOffset: Int
    /// Today's date text floats over the sky scene and carries a dark halo; a card background does not.
    var haloOnText: Bool = true

    @State private var showDayPicker = false

    private var logicalDay: Date {
        Calendar.current.date(byAdding: .day, value: -offset, to: Repository.logicalDay(Date()))
            ?? Repository.logicalDay(Date())
    }

    /// Header date, e.g. "Sat 13 Dec"; "Today"/"Yesterday" (`dayTitle`) sits on its own line under it.
    private var compactDate: String {
        logicalDay.formatted(
            .dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(AppLanguage.activeLocale))
    }

    /// Today / Yesterday / weekday for older days.
    private var dayTitle: String {
        switch offset {
        // #1013: these must localize, and the weekday name is formatted in the user's locale.
        case 0: return String(localized: "Today")
        case 1: return String(localized: "Yesterday")
        default: return logicalDay.formatted(.dateTime.weekday(.wide).locale(AppLanguage.activeLocale))
        }
    }

    /// Two-way binding for the graphical calendar: reads the shown day, writes back an offset.
    private var dayPickerBinding: Binding<Date> {
        Binding(
            get: { logicalDay },
            set: { newValue in
                offset = LiquidTodayView.pickedDayOffset(pickedDate: newValue,
                                                         anchorLogicalDay: Repository.logicalDay(Date()))
                showDayPicker = false
            }
        )
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                withAnimation(StrandMotion.interactive) {
                    offset = LiquidTodayView.clampedDayOffset(current: offset, delta: 1, maxOffset: maxOffset)
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(offset >= maxOffset ? StrandPalette.textTertiary : StrandPalette.textPrimary)
            .disabled(offset >= maxOffset)
            .accessibilityLabel("Previous day")
            Button { showDayPicker = true } label: {
                // Netto: date on top, "Today"/"Yesterday" under it, so the full date fits on narrow phones.
                VStack(spacing: 0) {
                    Text(compactDate)
                        .font(StrandFont.rounded(16).weight(.semibold))
                        .foregroundStyle(StrandPalette.textPrimary)
                    if offset <= 1 {
                        Text(dayTitle)
                            .font(StrandFont.caption)
                            .foregroundStyle(StrandPalette.textSecondary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .shadow(color: .black.opacity(haloOnText ? 0.4 : 0), radius: 8, y: 1)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(dayTitle). Tap to pick a day, swipe to change day.")
            .popover(isPresented: $showDayPicker) {
                DatePicker("", selection: dayPickerBinding, in: ...Repository.logicalDay(Date()),
                           displayedComponents: [.date])
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .padding(12)
                    .frame(minWidth: 320, minHeight: 360)
                    .liquidPopoverAdaptation()
            }
            Button {
                withAnimation(StrandMotion.interactive) {
                    offset = LiquidTodayView.clampedDayOffset(current: offset, delta: -1, maxOffset: maxOffset)
                }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(offset <= 0 ? StrandPalette.textTertiary : StrandPalette.textPrimary)
            .disabled(offset <= 0)
            .accessibilityLabel("Next day")
        }
        .frame(maxWidth: .infinity)
    }
}
