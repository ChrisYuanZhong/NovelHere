import Foundation
import ListeningCoordinator
import Storage
import Testing
@testable import NovelHere

/// Control Center playback state and Book Volume (decision 151).
@MainActor
struct OtherAppsControlsTests {
    @Test func controlReflectsThePlayer() throws {
        let group = try #require(BookControlState.shared.file?.deletingLastPathComponent())
        let url = group.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = BookControlState(file: url)
        let reader = BookControlState(file: url)
        #expect(!reader.isPlaying)
        for state in [PlayState.playing, .paused, .loading, .ended, .idle] {
            try writer.publish(#require(AppModel.controlIsPlaying(.init(state: state))))
            #expect(reader.isPlaying == (state == .playing || state == .loading))
        }
        var pending = NowPlayingSnapshot(state: .paused)
        pending.isPlayStarting = true
        #expect(AppModel.controlIsPlaying(pending) == false)
        pending.isPlayStarting = false
        pending.isPlayWaiting = true
        #expect(AppModel.controlIsPlaying(pending) == false)
        pending.isPlayWaiting = false
        pending.isCheckingForMix = true
        #expect(AppModel.controlIsPlaying(pending) == nil)
        pending.isCheckingForMix = false
        #expect(AppModel.controlIsPlaying(pending) == false)
    }

    @Test func bookVolumeMovesOnItsGridAndCatchesInTheMiddle() {
        #expect(BookVolumeRow.snapped(0.9) == 0)
        #expect(BookVolumeRow.snapped(-0.9) == 0)
        #expect(BookVolumeRow.snapped(3.2) == 3)
        #expect(BookVolumeRow.snapped(-3.3) == -3.5)
        #expect(BookVolumeRow.snapped(40) == ListeningSettings.bookVolumeRange.upperBound)
        #expect(BookVolumeRow.snapped(-40) == ListeningSettings.bookVolumeRange.lowerBound)
        #expect(BookVolumeRow.text(3).contains("+3"))
        #expect(BookVolumeRow.text(0) != BookVolumeRow.text(0.5))
    }
}
