import SwiftUI

/// Its subviews side by side while they fit at their ideal sizes, else stacked: what a
/// `ViewThatFits` over an `HStack` and a `VStack` of the same views shows, but with each view
/// laid out once. A view that presents a popover or keeps a session in its state (Speed,
/// Sleep Timer) then keeps them when a change of its label's width changes the arrangement;
/// under `ViewThatFits` the other branch's copy would replace it (audit app-player-bugs#3).
struct RowOrColumn: Layout {
    var spacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        if Self.fitsInRow(ideal, spacing: spacing, proposal: proposal) {
            return Self.rowSize(ideal, spacing: spacing)
        }
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) }
        return CGSize(
            width: sizes.map(\.width).max() ?? 0,
            height: sizes.map(\.height).reduce(0, +) + spacing * CGFloat(max(sizes.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        if Self.fitsInRow(ideal, spacing: spacing, proposal: proposal) {
            // Centered as an HStack centers them.
            var x = bounds.midX - Self.rowSize(ideal, spacing: spacing).width / 2
            for (subview, size) in zip(subviews, ideal) {
                subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            return
        }
        // Stacked and centered, as a VStack.
        let column = ProposedViewSize(width: bounds.width, height: nil)
        var y = bounds.minY
        for subview in subviews {
            let size = subview.sizeThatFits(column)
            subview.place(at: CGPoint(x: bounds.midX, y: y), anchor: .top, proposal: ProposedViewSize(size))
            y += size.height + spacing
        }
    }

    /// Whether the row of `ideal` sizes fits the proposal in both directions, as
    /// `ViewThatFits` tests its first choice.
    static func fitsInRow(_ ideal: [CGSize], spacing: CGFloat, proposal: ProposedViewSize) -> Bool {
        let row = rowSize(ideal, spacing: spacing)
        return row.width <= (proposal.width ?? .infinity) && row.height <= (proposal.height ?? .infinity)
    }

    static func rowSize(_ ideal: [CGSize], spacing: CGFloat) -> CGSize {
        CGSize(
            width: ideal.map(\.width).reduce(0, +) + spacing * CGFloat(max(ideal.count - 1, 0)),
            height: ideal.map(\.height).max() ?? 0)
    }
}
