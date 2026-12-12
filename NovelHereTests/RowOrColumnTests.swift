import CoreGraphics
import SwiftUI
import Testing
@testable import NovelHere

/// Speed and Sleep Timer side by side while the row fits, as `ViewThatFits` chose
/// (audit app-player-bugs#3).
struct RowOrColumnTests {
    private let buttons = [CGSize(width: 100, height: 44), CGSize(width: 140, height: 50)]

    @Test func theRowIsTheButtonsAndTheSpacing() {
        #expect(RowOrColumn.rowSize(buttons, spacing: 12) == CGSize(width: 252, height: 50))
    }

    @Test func aRowFitsUpToTheProposedWidthAndHeight() {
        #expect(RowOrColumn.fitsInRow(buttons, spacing: 12, proposal: ProposedViewSize(width: 252, height: nil)))
        #expect(!RowOrColumn.fitsInRow(buttons, spacing: 12, proposal: ProposedViewSize(width: 251, height: nil)))
        #expect(RowOrColumn.fitsInRow(buttons, spacing: 12, proposal: .unspecified))
        #expect(!RowOrColumn.fitsInRow(buttons, spacing: 12, proposal: ProposedViewSize(width: 400, height: 49)))
    }
}
