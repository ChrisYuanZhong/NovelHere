import SwiftUI
import UIKit

/// Where the system draws a sheet in the app's window. An iPad window at regular width before
/// iPadOS 26 shows every sheet as a card in the middle of the screen (a form sheet): a
/// shorter height there only cuts the card down from its top, still in the middle, so it is
/// no half sheet rising from the bottom edge, and the sheets made with one show their full
/// height there (`sheetDetents`). On an iPhone, in an iPad window at compact width, and on
/// iPadOS 26 and later (whose sheets rise from the bottom edge at regular width too, seen on
/// iPadOS 27) the heights stay as made.
///
/// The window's width class is the root's (`RootView`): a sheet's own environment says
/// compact even for a form sheet. The app has one window.
@Observable
@MainActor
final class SheetPlacement {
    static let shared = SheetPlacement()

    /// The window's horizontal size class, as the root lays out in it.
    var windowWidth: UserInterfaceSizeClass?

    /// Sheets show as cards in the middle of the screen, whatever height they ask for.
    var isCentered: Bool {
        Self.isCentered(
            idiom: UIDevice.current.userInterfaceIdiom, windowWidth: windowWidth,
            sheetsRiseFromBottom: Self.sheetsRiseFromBottom)
    }

    /// Sheets rise from the bottom edge as cards narrower than the window, the same card at
    /// every height: an iPad window at regular width from iPadOS 26 (on the iPad Air 11-inch
    /// simulator, iPadOS 27: 580 points wide, centered, 20 points above the screen's bottom
    /// edge, unscaled, every corner 32, in either orientation; `FloatingSheet.cardWidth`).
    var isRisingCard: Bool {
        Self.isRisingCard(
            idiom: UIDevice.current.userInterfaceIdiom, windowWidth: windowWidth,
            sheetsRiseFromBottom: Self.sheetsRiseFromBottom)
    }

    /// iPadOS 26 and later: sheets rise from the bottom edge at every window width.
    nonisolated static var sheetsRiseFromBottom: Bool {
        if #available(iOS 26, *) { true } else { false }
    }

    /// Whether a sheet is a card in the middle of the screen: an iPad window at regular width
    /// where sheets do not rise from the bottom edge there (before iPadOS 26). Pure.
    nonisolated static func isCentered(
        idiom: UIUserInterfaceIdiom, windowWidth: UserInterfaceSizeClass?, sheetsRiseFromBottom: Bool
    ) -> Bool {
        !sheetsRiseFromBottom && idiom == .pad && windowWidth == .regular
    }

    /// Whether a sheet is a card rising from the bottom edge: an iPad window at regular width
    /// where sheets rise from there (iPadOS 26 and later). Pure.
    nonisolated static func isRisingCard(
        idiom: UIUserInterfaceIdiom, windowWidth: UserInterfaceSizeClass?, sheetsRiseFromBottom: Bool
    ) -> Bool {
        sheetsRiseFromBottom && idiom == .pad && windowWidth == .regular
    }
}

extension View {
    /// The sheet's heights: `detents`, or only the large one where sheets are cards in the
    /// middle of the screen (`SheetPlacement.isCentered`).
    func sheetDetents(_ detents: Set<PresentationDetent>) -> some View {
        modifier(SheetDetents(detents: detents, selection: nil))
    }

    /// As `sheetDetents(_:)`, with the selected height: where only the large height is
    /// offered it reads large, and the selection kept for the other heights is left as it is.
    func sheetDetents(_ detents: Set<PresentationDetent>, selection: Binding<PresentationDetent>) -> some View {
        modifier(SheetDetents(detents: detents, selection: selection))
    }
}

private struct SheetDetents: ViewModifier {
    let detents: Set<PresentationDetent>
    let selection: Binding<PresentationDetent>?

    func body(content: Content) -> some View {
        let centered = SheetPlacement.shared.isCentered
        let offered: Set<PresentationDetent> = centered ? [.large] : detents
        if let selection {
            content.presentationDetents(offered, selection: centered ? .constant(.large) : selection)
        } else {
            content.presentationDetents(offered)
        }
    }
}
