import SwiftUI
import Testing
import UIKit

@testable import NovelHere

/// Where the pull's copy of the player draws its bar, against the real sheet's
/// (`PlayerSheetBar`).
@MainActor
struct PlayerSheetBarTests {
    private typealias Place = PlayerSheetBar.Place

    /// An iPhone's sheet has its bar the system's margin down, whatever that is there.
    @Test(arguments: [16.0, 20.0, 24.0]) func aSheetsBarIsItsMarginDown(margin: Double) {
        let copy = Place(barTop: 10, barHeight: 54, contentTop: 64)
        let guess = PlayerSheetBar.firstGuess(copy: copy, systemMargin: margin, isCard: false, placesByMargin: true)
        #expect(guess == Place(barTop: margin, barHeight: 54, contentTop: margin + 54))
        #expect(PlayerSheetBar.shift(from: copy, to: guess) == PlayerSheetBar.Shift(stack: margin - 10, content: 0))
    }

    /// An iPad's card, and a sheet before iOS 26, is not placed by the margin: no shift until
    /// the real one has been read.
    @Test func noGuessWhereTheMarginSaysNothing() {
        let copy = Place(barTop: 10, barHeight: 54, contentTop: 64)
        #expect(PlayerSheetBar.firstGuess(copy: copy, systemMargin: 20, isCard: true, placesByMargin: true) == copy)
        #expect(PlayerSheetBar.firstGuess(copy: copy, systemMargin: 20, isCard: false, placesByMargin: false) == copy)
    }

    /// A taller bar in the sheet: its items by half the difference, the content by all of it.
    @Test func aTallerBarMovesTheContentFurther() {
        let shift = PlayerSheetBar.shift(
            from: Place(barTop: 0, barHeight: 44, contentTop: 44), to: Place(barTop: 0, barHeight: 56, contentTop: 56))
        #expect(shift == PlayerSheetBar.Shift(stack: 6, content: 6))
    }

    /// A sheet seen on a screen is met there, not on another.
    @Test func theRealSheetReplacesTheGuess() {
        let bar = PlayerSheetBar()
        #expect(bar.shift(screenHeight: 900, isCard: false) == PlayerSheetBar.Shift())
        bar.copyLaidOut(Place(barTop: 10, barHeight: 54, contentTop: 64), systemMargin: 20)
        let guess = bar.shift(screenHeight: 700, isCard: false)
        bar.learn(Place(barTop: 17, barHeight: 58, contentTop: 75), screenHeight: 900)
        #expect(bar.shift(screenHeight: 900, isCard: false) == PlayerSheetBar.Shift(stack: 9, content: 2))
        #expect(bar.shift(screenHeight: 700, isCard: false) == guess)
    }

    /// The bar's height for a compact height not measured yet: the copy's first guess, then the
    /// real sheet's, but never changed under the sheet that is up.
    @Test func theBarsHeightHoldsWhileASheetIsUp() {
        let bar = PlayerSheetBar()
        #expect(bar.contentTop(screenHeight: 900, isCard: true) == nil)
        bar.copyLaidOut(Place(barTop: 10, barHeight: 54, contentTop: 64), systemMargin: 20)
        #expect(bar.contentTop(screenHeight: 900, isCard: true) == 64)
        let made = bar.contentTop(screenHeight: 900, isCard: FloatingSheet.drawsCards)
        bar.learn(Place(barTop: 17, barHeight: 58, contentTop: 75), screenHeight: 900)
        #expect(bar.contentTop(screenHeight: 900, isCard: FloatingSheet.drawsCards) == made)
        bar.sheetWent()
        #expect(bar.contentTop(screenHeight: 900, isCard: FloatingSheet.drawsCards) == 75)
    }

    /// The player's toolbar: a button, a title and a button (with no title a folding iPhone
    /// leaves the bar empty).
    private struct Page: View {
        var body: some View {
            NavigationStack {
                ScrollView { Text(verbatim: "x") }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") {} }
                        ToolbarItem(placement: .principal) { Text(verbatim: "Title") }
                        ToolbarItem(placement: .primaryAction) { Button("Book", systemImage: "book") {} }
                    }
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    /// The first guess against a real sheet of this device, whichever it is: the same place.
    /// (Not on a folding iPhone, whose sheet is narrower than its screen, nor before iOS 26:
    /// the copy glides there on the first open.)
    @Test func theGuessMeetsThisDevicesSheet() async throws {
        guard #available(iOS 26, *) else { return }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        let copy = UIHostingController(rootView: Page())
        root.addChild(copy)
        copy.view.frame = window.bounds.offsetBy(dx: 0, dy: window.bounds.midY)
        root.view.addSubview(copy.view)
        copy.didMove(toParent: root)
        let sheet = UIHostingController(rootView: Page())
        root.present(sheet, animated: false)
        var places: (copy: Place, sheet: Place)?
        for _ in 0..<100 where places == nil {
            try await Task.sleep(for: .milliseconds(30))
            if sheet.transitionCoordinator == nil, let real = Place(sheet: sheet), let own = Place(sheet: copy) {
                places = (own, real)
            }
        }
        let (own, real) = try #require(places)
        let sheetWidth = sheet.view.bounds.width
        sheet.dismiss(animated: false)
        let isCard = UIDevice.current.userInterfaceIdiom == .pad
        guard isCard || sheetWidth == window.bounds.width else { return }
        let guess = PlayerSheetBar.firstGuess(
            copy: own, systemMargin: root.systemMinimumLayoutMargins.leading, isCard: isCard, placesByMargin: true)
        #expect(guess == real)
    }
}
