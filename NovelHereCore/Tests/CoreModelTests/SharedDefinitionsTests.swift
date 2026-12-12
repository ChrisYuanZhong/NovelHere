import Testing
import CoreModel

@Suite struct SpeakableTextTests {
    @Test(arguments: ["你好", "a", "Z", "7", "…… 三", "Ⅳ", "½", "é", "한", "こ", "١", "(a)", "℃", "㈠", "①", "ª"])
    func speakable(text: String) {
        #expect(SpeakableText.hasSpeakableContent(text))
    }

    @Test(arguments: [
        "", " ", "\n\t\u{3000}", "……", "——", "！？。", "\"'()[]", "***", "+-=", "😀", "※", "★", "→",
        "\u{0301}", "\u{200B}", "\u{FEFF}", "\u{FFFC}", "\u{FFFD}", "\u{FFFE}", "\u{FFFF}", "\u{E000}", "\u{07}",
    ])
    func notSpeakable(text: String) {
        #expect(!SpeakableText.hasSpeakableContent(text))
    }

    /// The table is frozen (stored audio depends on it): pin how many code points of the
    /// Basic Multilingual Plane it calls speakable.
    @Test func basicPlaneCountIsPinned() {
        let count = (UInt32(0)...0xFFFF).count { SpeakableText.isSpeakable($0) }
        #expect(count == Self.pinnedBasicPlaneCount)
    }

    static let pinnedBasicPlaneCount = 55_754
}

@Suite struct RequestSizeTests {
    @Test func clampsToTheSettingRange() {
        #expect(RequestSize.clamped(-1) == 50)
        #expect(RequestSize.clamped(49) == 50)
        #expect(RequestSize.clamped(50) == 50)
        #expect(RequestSize.clamped(700) == 700)
        #expect(RequestSize.clamped(2000) == 2000)
        #expect(RequestSize.clamped(2001) == 2000)
        #expect(RequestSize.clamped(5000, to: RequestSize.largestRange) == 4096)
        #expect(RequestSize.range.contains(RequestSize.defaultCharacters))
        #expect(RequestSize.range.contains(RequestSize.smallPieceCharacters))
    }

    @Test func theFirstRequestSizeClampsToItsOwnRange() {
        #expect(FirstRequestSize.clamped(-1) == 50)
        #expect(FirstRequestSize.clamped(100) == 100)
        #expect(FirstRequestSize.clamped(500) == 500)
        #expect(FirstRequestSize.clamped(1000) == 500)
        #expect(FirstRequestSize.defaultCharacters <= RequestSize.defaultCharacters)
    }
}

/// FINAL v4's Play First: two choices, stored by raw value.
@Suite struct PlayFirstTests {
    @Test func theChoicesAndTheirStoredNames() {
        #expect(PlayFirst.allCases == [.current, .downloads])
        #expect(PlayFirst.default == .current)
        #expect(PlayFirst(rawValue: "current") == .current)
        #expect(PlayFirst(rawValue: "downloads") == .downloads)
        #expect(PlayFirst(rawValue: "online") == nil)
    }
}
