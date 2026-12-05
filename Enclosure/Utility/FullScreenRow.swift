import SwiftUI

/// Rows that come and go with full screen (the "<" row of each tab, the header-mode search row,
/// the home header itself). Same mechanic as Android: the row stays in the layout and its height
/// animates between 0 and its natural height in the same animation as the header, while it fades.
///
/// They used to be inserted / removed (`if visible { row }` with a move + opacity transition), and
/// some were removed 0.1s later outside any animation. The header, the row and the list then moved
/// at different times, so a half-faded band slid over the list ("shadow cutting") and the list jumped.
private struct FullScreenRowModifier: ViewModifier {
    let visible: Bool
    /// .top: the row opens downward (the "<" row). .bottom: the bottom stays in place while the top
    /// is cut away (the header rising into the top strip).
    let alignment: Alignment
    @State private var naturalHeight: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .background(
                GeometryReader { g in
                    Color.clear
                        .onAppear { naturalHeight = g.size.height }
                        .onChange(of: g.size.height) { naturalHeight = $0 }
                }
            )
            .frame(height: visible ? (naturalHeight > 0 ? naturalHeight : nil) : 0, alignment: alignment)
            .clipped()
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
    }
}

extension View {
    /// Keep this row in the layout and animate its height to 0 when `visible` is false.
    func fullScreenRow(visible: Bool, alignment: Alignment = .top) -> some View {
        modifier(FullScreenRowModifier(visible: visible, alignment: alignment))
    }
}
