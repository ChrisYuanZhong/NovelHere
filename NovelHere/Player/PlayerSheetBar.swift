import SwiftUI
import UIKit

/// Where the player's navigation bar stands in the real sheet and in the pull's copy of the
/// player (`PlayerPullPanel`), so the copy draws the player where the sheet that takes its
/// place does.
///
/// The two are the same view, but the system places a sheet's bar by rules of its own: from
/// iOS 26 an iPhone's sheet has it its system margin down (more on the larger iPhones), an
/// iPad's card where it is outside a sheet; on iOS 18 a sheet's bar is taller. Nothing here
/// is a number from a device: the copy's bar is read as laid out, and the sheet's from the
/// real one at rest (`learn`). Until one has been on screen the system's margin on this
/// device stands in for it (`firstGuess`); where that is not where the sheet has its bar, the
/// copy glides there before the sheet takes its place (`PlayerSheetHandOff.sheetShown`).
///
/// (It was 5.9 points fixed, read off one iPhone 18 Pro: on an iPhone 18 Pro Max the whole
/// player dropped 11 pixels as the sheet came, the owner, seen.)
@MainActor @Observable
final class PlayerSheetBar {
    static let shared = PlayerSheetBar()

    /// A navigation bar as laid out, from its stack's top, in the stack's own points.
    nonisolated struct Place: Equatable {
        var barTop: CGFloat
        var barHeight: CGFloat
        /// Where the content under it begins.
        var contentTop: CGFloat

        /// The line the bar centers its items on.
        var itemsLine: CGFloat { barTop + barHeight / 2 }
    }

    /// How the copy is moved to draw the player where the sheet does.
    nonisolated struct Shift: Equatable {
        /// The whole copy, down, for the bar's items to meet the sheet's.
        var stack: CGFloat = 0
        /// The content under the bar, further down (a taller bar in the sheet).
        var content: CGFloat = 0
    }

    /// The copy's bar and the system's side margin around it, as the copy waits hidden.
    private(set) var copy: (place: Place, systemMargin: CGFloat)?
    /// The real sheet's bar as last seen at rest in this process, by screen height.
    private(set) var sheet: [CGFloat: Place] = [:]
    /// The top bar the sheet now up was made with, by screen height, where reading its real
    /// bar since would change `contentTop` (`sheetWent`).
    private var held: [CGFloat: CGFloat] = [:]

    /// The copy's bar was laid out.
    func copyLaidOut(_ place: Place, systemMargin: CGFloat) {
        guard copy?.place != place || copy?.systemMargin != systemMargin else { return }
        copy = (place, systemMargin)
    }

    /// The real sheet's bar, at rest.
    func learn(_ place: Place, screenHeight: CGFloat) {
        guard screenHeight > 0, sheet[screenHeight] != place else { return }
        if held[screenHeight] == nil {
            held[screenHeight] = contentTop(screenHeight: screenHeight, isCard: FloatingSheet.drawsCards)
                ?? PlayerSheetHeight.estimatedBar
        }
        sheet[screenHeight] = place
    }

    /// How tall the sheet's top bar is, the grabber's band included, for a compact height no
    /// sheet has measured yet (`PlayerSheetHeight.bar`): the real sheet's if one has been seen,
    /// else its first guess from the copy as laid out; nil with neither. While a sheet is up it
    /// stays what that sheet was made with, though its real bar is read meanwhile: its detent,
    /// and the panels that close it or take it under a finger, never move for it.
    func contentTop(screenHeight: CGFloat, isCard: Bool) -> CGFloat? {
        if let held = held[screenHeight] { return held }
        let top = sheet[screenHeight]?.contentTop ?? copy.map {
            Self.firstGuess(copy: $0.place, systemMargin: $0.systemMargin, isCard: isCard, placesByMargin: Self.placesByMargin)
                .contentTop
        }
        guard let top, top.isFinite, top > 0 else { return nil }
        return top
    }

    /// The sheet has gone: the next one is made with the bar as it was read.
    func sheetWent() {
        if !held.isEmpty { held = [:] }
    }

    /// The copy's shift on this screen; none before the copy has been laid out.
    func shift(screenHeight: CGFloat, isCard: Bool) -> Shift {
        guard let copy else { return Shift() }
        let place = sheet[screenHeight]
            ?? Self.firstGuess(copy: copy.place, systemMargin: copy.systemMargin, isCard: isCard, placesByMargin: Self.placesByMargin)
        return Self.shift(from: copy.place, to: place)
    }

    /// The copy's shift for a sheet with its bar at `place`.
    func shift(to place: Place) -> Shift {
        copy.map { Self.shift(from: $0.place, to: place) } ?? Shift()
    }

    /// Whether the system places a sheet's bar by its margin (iOS 26 and later).
    private static var placesByMargin: Bool {
        if #available(iOS 26, *) { return true }
        return false
    }

    /// The sheet's bar before one has been seen: the copy's, the system's margin down where
    /// the system places it by that. Pure.
    nonisolated static func firstGuess(copy: Place, systemMargin: CGFloat, isCard: Bool, placesByMargin: Bool) -> Place {
        guard placesByMargin, !isCard else { return copy }
        return Place(
            barTop: systemMargin, barHeight: copy.barHeight, contentTop: copy.contentTop + systemMargin - copy.barTop)
    }

    /// What moves a player laid out with its bar at `copy` to where `sheet` has it. Pure.
    nonisolated static func shift(from copy: Place, to sheet: Place) -> Shift {
        let stack = sheet.itemsLine - copy.itemsLine
        return Shift(stack: stack, content: sheet.contentTop - copy.contentTop - stack)
    }
}

extension PlayerSheetBar.Place {
    /// The bar of the navigation stack `page` is in; nil outside one or before its layout.
    @MainActor init?(page: UIViewController) {
        guard let stack = page.navigationController, let view = page.viewIfLoaded, view.window != nil else { return nil }
        let bar = stack.navigationBar
        guard bar.bounds.height > 0 else { return nil }
        self.init(
            barTop: bar.frame.minY, barHeight: bar.frame.height,
            contentTop: view.convert(CGPoint(x: 0, y: view.safeAreaInsets.top), to: stack.view).y)
    }

    /// The bar of the first navigation stack in `controller`, with its first page showing.
    @MainActor init?(sheet controller: UIViewController) {
        var waiting = [controller]
        while !waiting.isEmpty {
            let next = waiting.removeFirst()
            if let stack = next as? UINavigationController {
                guard stack.viewControllers.count == 1, let page = stack.topViewController else { return nil }
                self.init(page: page)
                return
            }
            waiting += next.children
        }
        return nil
    }
}

/// In the background of the copy's first page: reports its bar as it is laid out.
struct PlayerBarReader: UIViewRepresentable {
    let onBar: (_ place: PlayerSheetBar.Place, _ systemMargin: CGFloat) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.onBar = onBar
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        (uiView as? ReaderView)?.onBar = onBar
    }

    private final class ReaderView: UIView {
        var onBar: ((PlayerSheetBar.Place, CGFloat) -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            report()
        }

        private func report() {
            // Once the pass laying the bar out is over.
            Task { [weak self] in
                guard let self else { return }
                var responder = next
                while let current = responder, !(current is UIViewController) { responder = current.next }
                guard let page = responder as? UIViewController, let place = PlayerSheetBar.Place(page: page) else { return }
                onBar?(place, page.systemMinimumLayoutMargins.leading)
            }
        }
    }
}
