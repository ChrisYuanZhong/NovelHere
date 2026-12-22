import AVFAudio
import Foundation
import Testing
@testable import NovelHere

/// What stops a sample from the outside (`SamplePlayer.silences`).
struct SamplePlayerTests {
    @Test func aSampleStopsWhenTheSessionIsSilencedNotWhenItsInterruptionEnds() {
        func silences(_ info: [AnyHashable: Any]?) -> Bool {
            SamplePlayer.silences(Notification(name: Notification.Name("session"), userInfo: info))
        }
        #expect(silences([AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]))
        #expect(!silences([AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue]))
        // iOS 27's notification has no type: it comes only when the session goes inactive.
        #expect(silences(nil))
    }
}
