import SwiftUI

/// The player sheet's size where it is a card in the middle of the screen (an iPad window at
/// regular width before iPadOS 26, `SheetPlacement.isCentered`, `fitsPlayer`): the form
/// sheet's width, and the player's ideal height (`FullPlayerView`'s, the whole player's as it
/// measured it) where that is taller than the form sheet's own (580 by 640 on the iPad Air
/// 11-inch simulator, iPadOS 18.6, where the player needs 753 at the default text size, so
/// its voice row was cut off). The system keeps the card inside the window's margins (asked
/// for 2000 points it drew 1090, 45 above and below in portrait), and the player scrolls in
/// it where the window is shorter. The system asks again whenever the root's ideal height
/// changes, and only then (not when this value changes). Elsewhere the system's own size,
/// with the root never measured for it.
struct PlayerCardSizing: PresentationSizing {
    var fitsPlayer: Bool

    func proposedSize(for root: PresentationSizingRoot, context: PresentationSizingContext) -> ProposedViewSize {
        guard fitsPlayer else { return AutomaticPresentationSizing.automatic.proposedSize(for: root, context: context) }
        let form = FormPresentationSizing.form.proposedSize(for: root, context: context)
        // The player's navigation stack has no ideal height of its own (0 when asked): the
        // one asked is the frame's the player sets around it.
        let ideal = root.sizeThatFits(ProposedViewSize(width: form.width, height: nil)).height
        return ProposedViewSize(width: form.width, height: max(form.height ?? 0, ideal))
    }
}
