import CoreGraphics
import Testing
import UIKit
@testable import NovelHere

/// The status bar's place (PLAN 4.5): the reader's text keeps it whether the status bar shows
/// or not, so the bars never move the text. An iPad's window takes the status bar into its
/// safe area only while it shows (24 points on an iPad Pro 13-inch, iOS 27).
struct StatusBarPlaceTests {
    private let portrait = CGSize(width: 1_032, height: 1_376)
    private let shown = UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)
    private let hidden = UIEdgeInsets(top: 0, left: 0, bottom: 20, right: 0)

    private func geometry(_ insets: UIEdgeInsets, size: CGSize) -> ScrollGeometry {
        ScrollGeometry(page: PageGeometry(size: size, safeArea: insets, margin: 20), readingTop: insets.top)
    }

    /// Seen once with the status bar shown (the library, or the reader's bars), its place is
    /// kept with the status bar hidden: the same insets, the same text geometry.
    @Test func theBarsNeverMoveTheTextOnAnIPad() {
        var place = StatusBarPlace()
        place.note(shown, size: portrait)
        place.note(hidden, size: portrait)
        #expect(place.insets(hidden, size: portrait) == shown)
        #expect(place.insets(shown, size: portrait) == shown)
        #expect(geometry(place.insets(hidden, size: portrait), size: portrait)
            == geometry(place.insets(shown, size: portrait), size: portrait))
        // Not its window's safe area alone, which moved the text by the status bar's height.
        #expect(geometry(hidden, size: portrait) != geometry(shown, size: portrait))
    }

    /// Each window size has its own: the iPad in landscape keeps its own place once seen, an
    /// iPhone in landscape, which never shows the status bar, is not given portrait's, and a
    /// size not seen yet is its safe area as it is.
    @Test func eachSizeKeepsItsOwnPlace() {
        var place = StatusBarPlace()
        let landscape = CGSize(width: 1_376, height: 1_032)
        #expect(place.insets(hidden, size: landscape) == hidden)
        place.note(shown, size: landscape)
        #expect(place.insets(hidden, size: landscape) == shown)
        #expect(place.insets(hidden, size: portrait) == hidden)
        let phone = CGSize(width: 402, height: 874)
        let phoneLandscape = CGSize(width: 874, height: 402)
        let island = UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)
        place.note(island, size: phone)
        let sides = UIEdgeInsets(top: 0, left: 62, bottom: 21, right: 62)
        place.note(sides, size: phoneLandscape)
        #expect(place.insets(sides, size: phoneLandscape) == sides)
        #expect(place.insets(island, size: phone) == island)
    }

    /// A window that fills an iPad's screen gives the screen turned the same place: rotated
    /// with the reader's bars hidden (the Full Screen Apps setting keeps it filling the
    /// screen), the first bars shown do not move the text. A window that does not fill the
    /// screen, or an iPhone's (no status bar in landscape), gives its turned size nothing.
    @Test func aFullScreenIPadWindowGivesTheScreenTurnedItsPlace() {
        let landscape = CGSize(width: 1_376, height: 1_032)
        var place = StatusBarPlace()
        place.note(shown, size: portrait, fillsIPadScreen: true)
        #expect(place.insets(hidden, size: landscape) == UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0))
        #expect(place.insets(hidden, size: portrait) == shown)
        // The bars hidden there later lower nothing, either way round.
        place.note(hidden, size: landscape, fillsIPadScreen: true)
        #expect(place.insets(hidden, size: portrait) == shown)
        #expect(place.insets(hidden, size: landscape).top == 24)
        // A window of its own size (Windowed Apps), or an iPhone's: its own size only.
        var windowed = StatusBarPlace()
        windowed.note(shown, size: CGSize(width: 700, height: 900))
        #expect(windowed.insets(hidden, size: CGSize(width: 900, height: 700)) == hidden)
        var phone = StatusBarPlace()
        let island = UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)
        let sides = UIEdgeInsets(top: 0, left: 62, bottom: 21, right: 62)
        phone.note(island, size: CGSize(width: 402, height: 874))
        #expect(phone.insets(sides, size: CGSize(width: 874, height: 402)) == sides)
    }

    /// With the memory full, a full-screen window's own size is kept when its turned size
    /// starts the memory again.
    @Test func aFullMemoryKeepsTheWindowsOwnSize() {
        var place = StatusBarPlace()
        for width in 0..<(StatusBarPlace.maximumSizes - 1) {
            place.note(shown, size: CGSize(width: 500 + width, height: 900))
        }
        place.note(shown, size: portrait, fillsIPadScreen: true)
        #expect(place.insets(hidden, size: portrait) == shown)
    }

    /// A window resized freely starts the memory again past `maximumSizes`, keeping the size
    /// that came last.
    @Test func manySizesStartTheMemoryAgain() {
        var place = StatusBarPlace()
        for width in 0..<StatusBarPlace.maximumSizes {
            place.note(shown, size: CGSize(width: 500 + width, height: 900))
        }
        #expect(place.insets(hidden, size: CGSize(width: 500, height: 900)) == shown)
        place.note(shown, size: CGSize(width: 700, height: 900))
        #expect(place.insets(hidden, size: CGSize(width: 700, height: 900)) == shown)
        #expect(place.insets(hidden, size: CGSize(width: 500, height: 900)) == hidden)
    }
}
