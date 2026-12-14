import SwiftUI

#if os(iOS)
/// The one dismiss control for iOS sheets: a small subdued circle with an `xmark`, replacing the
/// navigation-bar "Done"/"Close" capsule. The glyph is small; the tappable area is the full 44 pt.
public struct NoopSheetCloseButton: View {
    private let action: () -> Void
    private static let glyphDiameter: CGFloat = 30
    private static let hitSide: CGFloat = 44

    public init(action: @escaping () -> Void) { self.action = action }

    public var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(StrandPalette.textSecondary)
                .frame(width: Self.glyphDiameter, height: Self.glyphDiameter)
                .background(Circle().fill(StrandPalette.surfaceInset))
                .frame(width: Self.hitSide, height: Self.hitSide)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Close"))
    }
}

private struct NoopSheetCloseModifier: ViewModifier {
    let hidesNavigationBar: Bool

    func body(content: Content) -> some View {
        // Netto: no close control at all — the visible grabber says "swipe down to close", and the
        // page starts right under it.
        content
            .presentationDragIndicator(.visible)
            .modifier(HideNavBar(hidden: hidesNavigationBar))
    }
}

private struct HideNavBar: ViewModifier {
    let hidden: Bool
    func body(content: Content) -> some View {
        if hidden { content.toolbar(.hidden, for: .navigationBar) } else { content }
    }
}

public extension View {
    /// Dismiss a sheet with a small top-right X instead of a "Done" toolbar button. Apply to the
    /// sheet's root content (inside its `NavigationStack`). Hides the navigation bar so content
    /// starts right under the grabber; pass `hidesNavigationBar: false` when the bar carries other
    /// actions. Swipe-down dismissal is untouched. iOS only: guard call sites with `#if os(iOS)`.
    func noopSheetClose(hidesNavigationBar: Bool = true) -> some View {
        modifier(NoopSheetCloseModifier(hidesNavigationBar: hidesNavigationBar))
    }
}
#endif
