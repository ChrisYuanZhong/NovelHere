import CoreGraphics
import Observation

/// The full player over the reader (requests-10 decision 65, addendum A5). At the compact
/// height the sheet is nonmodal, as the HIG's Sheets page recommends for supplementary
/// controls that act on the parent view while people keep using it: the reader is not
/// dimmed and keeps its touches, and only the sheet's own Close, a swipe down on it or Open
/// in Reader closes it. At the large height it is modal, as before. The same page asks for
/// one sheet at a time: a reader action that presents something of its own closes the
/// player first and presents once the player is gone.
enum PlayerOverReader {
    /// Between Back to Listening Position's capsule and the compact sheet's top edge.
    static let returnButtonGap: CGFloat = 10
    /// How far the button's capsule is drawn past its band (`PageGeometry.footerHeight`) on
    /// either side.
    static let returnButtonOverhang: CGFloat = 5

    /// A sheet whose bottom is this close to the screen's is a bottom sheet.
    static let bottomSlack: CGFloat = 64

    /// The player sheet's top on screen, in whole points, while its frame is a bottom
    /// sheet's; nil without a frame, or for the frame a sheet reports once it has left the
    /// window (seen: its own size at the origin).
    static func sheetTop(of frame: CGRect?, screenHeight: CGFloat) -> CGFloat? {
        guard let frame, frame.maxY >= screenHeight - bottomSlack else { return nil }
        return frame.minY.rounded()
    }

    /// The reader takes touches, and its own controls and 回到朗读位置 work, while the player
    /// is up at the compact height (and not while it is large, or while nothing is up).
    static func isReaderUsable(under detent: PlayerDetent?) -> Bool {
        detent == .compact
    }

    /// From the screen's bottom edge to the bottom of 回到朗读位置's band, so that its capsule
    /// ends `returnButtonGap` above the compact sheet's top (`sheetTop`, in screen points);
    /// `footerBottom`, its own line, with no sheet to sit on or a sheet lower than that line
    /// (one going away), so it never drops onto the bottom bar or the home indicator.
    static func returnButtonBottom(sheetTop: CGFloat?, screenHeight: CGFloat, footerBottom: CGFloat) -> CGFloat {
        guard let sheetTop, screenHeight > 0 else { return footerBottom }
        return max(screenHeight - sheetTop + returnButtonGap + returnButtonOverhang, footerBottom)
    }

    /// What a reader action that presents (Contents, Appearance, Look Up, an alert, closing
    /// the book) does now.
    enum Route: Equatable {
        /// Nothing of the player's is on screen: present at once.
        case presentNow
        /// The player is up: close it, and present once its dismissal has finished.
        case closePlayerFirst
        /// The player is going: present once its dismissal has finished.
        case afterPlayer
    }

    /// One sheet at a time: `isPlayerPresented` is true from the player's opening until its
    /// dismissal has finished; `isPlayerShowing`, until it was asked to go.
    static func route(isPlayerPresented: Bool, isPlayerShowing: Bool) -> Route {
        guard isPlayerPresented else { return .presentNow }
        return isPlayerShowing ? .closePlayerFirst : .afterPlayer
    }
}

/// Where the player sheet is while it is up over the reader: its top for 回到朗读位置 above
/// it, and its drawn top and layout's travel for the dimming the reader draws under it. They
/// change with every frame the sheet moves, so only the button's own line and the dimming
/// read them: the reader's page is not drawn again per report (as decision 65 keeps the
/// reader's copy of the frame out of what the page observes).
@Observable
final class PlayerSheetPlacement {
    /// `PlayerOverReader.sheetTop`: nil with no player sheet, or none at the bottom.
    var top: CGFloat?
    /// The sheet's drawn top (window points) and its layout's share of the large height, for
    /// the reader's dimming; nil and 0 with no sheet.
    var drawnTop: CGFloat?
    var travel: CGFloat = 0
    /// The reader is dimmed under the sheet (above compact), covered as under a modal sheet:
    /// changes only as the dimming comes and goes.
    var coversReader = false
}
