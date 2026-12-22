import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import NovelHere

/// What the real player sheet taught, kept across launches (`PlayerSheetMemory`).
@MainActor
struct PlayerSheetMemoryTests {
    private let sheet = FloatingSheet(
        scale: 0.95, bottom: 960, glassBottom: 990, cornerRadius: 36, bottomCornerRadius: 50)

    @Test func itIsKeptForAWindowSizeAndASystem() {
        let made = TestDefaults.make("PlayerSheetMemoryTests.kept")
        defer { TestDefaults.remove(made) }
        let size = CGSize(width: 402, height: 1011), turned = CGSize(width: 1011, height: 402)
        PlayerSheetMemory.remember(for: size, in: made.defaults, system: "27.1") { $0.sheet = sheet }
        PlayerSheetMemory.remember(for: size, in: made.defaults, system: "27.1") { $0.bars["large"] = 71 }
        let kept = PlayerSheetMemory.remembered(for: size, in: made.defaults, system: "27.1")
        #expect(kept?.sheet == sheet && kept?.bars == ["large": 71])
        #expect(PlayerSheetMemory.remembered(for: turned, in: made.defaults, system: "27.1") == nil)
        #expect(PlayerSheetMemory.remembered(for: size, in: made.defaults, system: "27.2") == nil)
    }

    @Test func aRestoreFillsOnlyWhatWasNotReadLive() {
        let made = TestDefaults.make("PlayerSheetMemoryTests.restore")
        defer { TestDefaults.remove(made) }
        let size = CGSize(width: 402, height: 1012), height = size.height
        let bars = PlayerSheetHeight.rememberedBar, columns = PlayerSheetHeight.remembered
        defer {
            PlayerSheetHeight.rememberedBar = bars
            PlayerSheetHeight.remembered = columns
            FloatingSheet.learned[height] = nil
            FloatingSheet.learnedLargeCornerRadius[height] = nil
        }
        PlayerSheetHeight.rememberedBar = [.large: 66]
        PlayerSheetHeight.remembered = [:]
        PlayerSheetMemory.remember(for: size, in: made.defaults) {
            $0.sheet = sheet
            $0.largeCornerRadius = -1
            $0.bars = [PlayerSheetMemory.textSizeKey(.large): 71, PlayerSheetMemory.textSizeKey(.xLarge): 72]
            $0.columns = [PlayerSheetMemory.textSizeKey(.large): 0, PlayerSheetMemory.textSizeKey(.xLarge): 160]
        }
        PlayerSheetMemory.restore(for: size, from: made.defaults)
        #expect(FloatingSheet.learned[height] == sheet)
        #expect(PlayerSheetHeight.rememberedBar == [.large: 66, .xLarge: 72])
        // Not positive: not used.
        #expect(FloatingSheet.learnedLargeCornerRadius[height] == nil)
        #expect(PlayerSheetHeight.remembered == [.xLarge: 160])
    }

    @Test func aShapeThatCannotBeDrawnIsNotUsed() {
        var broken = sheet
        #expect(broken.isUsable)
        broken.scale = 0
        #expect(!broken.isUsable)
        broken = sheet
        broken.bottom = .infinity
        #expect(!broken.isUsable)
        // Square bottom corners are a shape.
        broken = sheet
        broken.bottomCornerRadius = 0
        #expect(broken.isUsable)
        let keys = Set(DynamicTypeSize.allCases.map { PlayerSheetMemory.textSizeKey($0) })
        #expect(keys.count == DynamicTypeSize.allCases.count)
    }
}
