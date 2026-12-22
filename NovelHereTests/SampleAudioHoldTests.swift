import Testing
@testable import NovelHere

/// When a sample or a voice's preview gives the audio session back. Serialized: the holds
/// share the app's one session.
@Suite(.serialized) @MainActor
struct SampleAudioHoldTests {
    private final class Releases {
        var names: [String] = []
    }

    private let releases = Releases()

    private func hold(_ name: String) -> SampleAudioHold {
        SampleAudioHold { [releases] in releases.names.append(name) }
    }

    @Test func theSessionIsGivenBackOnceWhenTheSampleEnds() async {
        let sample = hold("sample")
        sample.end()
        sample.end()
        await SampleAudioHold.releasing?.value
        #expect(releases.names == ["sample"])
    }

    /// A preview replaced by another voice's leaves the session to that one.
    @Test func aSampleReplacedByAnotherGivesNothingBack() async {
        let first = hold("first")
        let second = hold("second")
        first.end()
        await SampleAudioHold.releasing?.value
        #expect(releases.names.isEmpty)
        second.end()
        await SampleAudioHold.releasing?.value
        #expect(releases.names == ["second"])
    }

    /// Another one begun right after the end, before the session was given back.
    @Test func aSampleBegunRightAfterTheEndKeepsTheSession() async {
        hold("first").end()
        let second = hold("second")
        await SampleAudioHold.releasing?.value
        #expect(releases.names.isEmpty)
        second.end()
        await SampleAudioHold.releasing?.value
        #expect(releases.names == ["second"])
    }
}
