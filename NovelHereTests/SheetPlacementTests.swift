import SwiftUI
import Testing
import UIKit
@testable import NovelHere

/// Where sheets are cards in the middle of the screen, offering only their full height: an
/// iPad window at regular width before iPadOS 26 (on iPadOS 18.6 a half height cut the
/// centered card down from its top).
struct SheetPlacementTests {
    @Test func anIPadWindowAtRegularWidthCentersSheetsBeforeIPadOS26() {
        #expect(SheetPlacement.isCentered(idiom: .pad, windowWidth: .regular, sheetsRiseFromBottom: false))
    }

    @Test func sheetsRisingFromTheBottomKeepTheirHeights() {
        #expect(!SheetPlacement.isCentered(idiom: .pad, windowWidth: .regular, sheetsRiseFromBottom: true))
    }

    @Test func aCompactIPadWindowAndAnIPhoneKeepTheirHeights() {
        #expect(!SheetPlacement.isCentered(idiom: .pad, windowWidth: .compact, sheetsRiseFromBottom: false))
        #expect(!SheetPlacement.isCentered(idiom: .pad, windowWidth: nil, sheetsRiseFromBottom: false))
        // A large iPhone in landscape is regular width; its sheets show full height anyway.
        #expect(!SheetPlacement.isCentered(idiom: .phone, windowWidth: .regular, sheetsRiseFromBottom: false))
    }
}
