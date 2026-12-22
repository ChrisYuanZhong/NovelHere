import Foundation
import Listening
import ListeningShared
import Testing
import TTSPlanning
@testable import NovelHere

/// What `DownloadsModel` keeps for the screens beside the records.
@MainActor struct DownloadsModelTests {
    /// A bar shown again starts from the one last read; it goes with its download, and one
    /// read as the download went is not kept.
    @Test func theLastBarGoesWithItsDownload() {
        let model = DownloadsModel()
        let record = DownloadTextTests.record()
        let bar = DownloadBar(
            segments: [DownloadBar.Segment(lower: 0.2, upper: 0.5)], position: nil, firstChapter: nil, lastChapter: nil)
        model.keep(bar, of: record.id)
        #expect(model.lastBar(of: record.id) == nil)

        model.apply([record])
        model.keep(bar, of: record.id)
        model.apply([DownloadTextTests.record(state: .finished, done: 1)])
        #expect(model.lastBar(of: record.id) == bar)
        model.apply([])
        #expect(model.lastBar(of: record.id) == nil)
    }

    /// Each view that shows the storage figures counts until its task is canceled.
    @Test func theStorageFiguresAreFollowedWhileAViewShowsThem() async {
        let model = DownloadsModel()
        let first = Task { await model.followStorage() }
        let second = Task { await model.followStorage() }
        while model.storageFollowers < 2 { await Task.yield() }
        first.cancel()
        await first.value
        #expect(model.storageFollowers == 1)
        second.cancel()
        await second.value
        #expect(model.storageFollowers == 0)
    }
}
