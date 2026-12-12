import Foundation
import UIKit

/// How the text moves as the listening sentence changes (requests-10, decision 64: read-along,
/// `ReadAlong`, replaces decision 48's test of whether the sentence highlighted until then was
/// on screen). The quiet second after a touch stays a hold: a change that comes while a
/// finger is on the surface, the sentence menu is up or a scrub holds, or under
/// `quietSeconds` after the last touch, moves nothing and is not owed (`SurfaceTouch`).
enum AutoFollow {
    /// How the text moves as the listening sentence changes.
    enum Move: Equatable {
        /// Playback started, from any control: the sentence comes into view whatever the
        /// user is doing (requests-5 decision 39; an explicit reveal).
        case reveal
        /// Read-along follows the sentence (`ReadAlong.sentenceChanged`).
        case follow
    }

    /// How long the surface must be left alone before a change may move the text.
    static let quietSeconds: CFTimeInterval = 1
}

/// The user's hands on the reading surface, the holds of read-along (decisions 48, 64): the
/// fingers down on it now (`SurfaceTouchRecognizer`), the holds that keep it still without a
/// finger on it (a scrub from the bottom bar), and when the user last touched or moved it.
/// Times are `CACurrentMediaTime()` seconds, the timebase of `UITouch.timestamp`.
struct SurfaceTouch: Equatable {
    private(set) var fingersDown = 0
    private(set) var holds = 0
    /// The last finger down or up, move of the user's, or hold's start or end.
    private(set) var lastActivity: CFTimeInterval = -.infinity

    /// Fingers came down on the surface.
    mutating func began(count: Int, at time: CFTimeInterval) {
        fingersDown += max(count, 0)
        noteActivity(at: time)
    }

    /// Fingers lifted, or the system took them (canceled); never below none.
    mutating func ended(count: Int, at time: CFTimeInterval) {
        fingersDown = max(fingersDown - max(count, 0), 0)
        noteActivity(at: time)
    }

    /// The user moved the text, or something of theirs on it came to an end (a fling's
    /// momentum, a finger's page turn, a jump from the contents): it counts as a touch now.
    mutating func noteActivity(at time: CFTimeInterval) {
        lastActivity = max(lastActivity, time)
    }

    /// Something holds the text still without a finger on the surface (a scrub).
    mutating func beginHold(at time: CFTimeInterval) {
        holds += 1
        noteActivity(at: time)
    }

    /// A hold let go: the surface counts as touched now.
    mutating func endHold(at time: CFTimeInterval) {
        holds = max(holds - 1, 0)
        noteActivity(at: time)
    }

    /// The surface was replaced (another page turn): fingers on the old one no longer count.
    mutating func surfaceChanged() {
        fingersDown = 0
    }

    /// Nothing is on the surface or holding it, and nothing touched it for `quietSeconds`.
    func isQuiet(at now: CFTimeInterval) -> Bool {
        fingersDown == 0 && holds == 0 && now - lastActivity >= AutoFollow.quietSeconds
    }
}

/// Where text counts as on screen for 回到朗读位置 and read-along (requests-6 decision 54,
/// requests-10 decision 64), in the surface view's y (the whole screen): inside the safe
/// area, so not under the Dynamic Island or the status bar's place nor over the home
/// indicator; with the bars shown, below the top bar too (the surface view's own safe area
/// leaves it out) and above the bottom bar (`ReaderChrome.bottomBarInset`: it floats over the
/// surface and leaves its safe area alone); and above the reader's player sheet while it
/// covers part of the text (`sheetTop`, `SheetCover`). A line only outside it is off screen.
enum ReadableBand {
    static func of(
        height: CGFloat, viewInsets: UIEdgeInsets, windowInsets: UIEdgeInsets, bottomBarInset: CGFloat,
        sheetTop: CGFloat? = nil
    ) -> Range<CGFloat> {
        let top = max(viewInsets.top, windowInsets.top)
        let bottom = min(height - max(viewInsets.bottom, windowInsets.bottom, bottomBarInset), sheetTop ?? .infinity)
        return top..<max(top, bottom)
    }
}

/// The reader's player sheet over the text (requests-10): its top, in the surface view's y,
/// when it covers the lower part of the text, so the readable band ends there; nil when it
/// does not count. A sheet counts when it is about as wide as the screen (an iPad's form
/// sheet is not), reaches down to the bottom (the floating compact sheet stops a little
/// above it), and leaves at least `minimumTextShare` of the band above it: the large detent
/// (and an iPhone in landscape, where the sheet is full height) hides the reader, which then
/// follows the whole band, so the text is in place when the sheet comes down or goes.
enum SheetCover {
    static let minimumWidthShare: CGFloat = 0.85
    /// The floating compact sheet's gap under it is at most about 41 points (a home
    /// indicator's band at 0.96, and the glass's inset); a form sheet's is far more.
    static let bottomSlack: CGFloat = PlayerOverReader.bottomSlack
    static let minimumTextShare: CGFloat = 0.3

    /// `sheet`: the sheet's frame on screen, in the view's coordinates; `size`: the view's;
    /// `band`: the readable band without the sheet.
    static func top(of sheet: CGRect?, in size: CGSize, over band: Range<CGFloat>) -> CGFloat? {
        guard let sheet, sheet.width >= minimumWidthShare * size.width, sheet.maxY >= size.height - bottomSlack,
            sheet.minY >= band.lowerBound + minimumTextShare * (band.upperBound - band.lowerBound)
        else { return nil }
        return sheet.minY
    }
}
