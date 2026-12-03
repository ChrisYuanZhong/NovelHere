import Foundation
import Testing
import TTSPlanning
@testable import ListeningShared

/// design-3 §5.4: the background task's progress never goes backward.
@Suite struct DownloadProgressTests {
    let id = DownloadID(rawValue: "d")

    func flight(_ characters: Int, received: Int, expected: Int) -> DownloadInFlight {
        DownloadInFlight(downloadID: id, characters: characters, receivedBytes: received, expectedBytes: expected)
    }

    @Test func theInFlightShareIsCappedAt90Percent() {
        #expect(DownloadProgress.actualCompleted(storedCharacters: 100, inFlight: [flight(1_000, received: 500, expected: 1_000)]) == 600)
        #expect(DownloadProgress.actualCompleted(storedCharacters: 0, inFlight: [flight(1_000, received: 5_000, expected: 1_000)]) == 900)
        #expect(DownloadProgress.actualCompleted(storedCharacters: 0, inFlight: [flight(1_000, received: 10, expected: 0)]) == 0)
    }

    @Test func aCutResponseRaisesTheTotalInstead() {
        var progress = DownloadProgress()
        // 1,000 to buy, 900 of the response's share received.
        #expect(progress.update(storedCharacters: 0, holeCharacters: 1_000, inFlight: [flight(1_000, received: 950, expected: 1_000)])
            == (900, 1_000))
        // Cut: nothing kept, all 1,000 to buy again. The ring holds still; the total grows.
        let cut = progress.update(storedCharacters: 0, holeCharacters: 1_000)
        #expect(cut.completed == 900)
        #expect(cut.total == 1_900)
        // Bought again: it moves on and reaches the total exactly.
        #expect(progress.update(storedCharacters: 700, holeCharacters: 300).completed == 900)
        let done = progress.update(storedCharacters: 1_000, holeCharacters: 0)
        #expect(done.completed == 1_000 && done.total == 1_000)
    }

    @Test func completedNeverDecreases() {
        var progress = DownloadProgress()
        var last: Int64 = 0
        let steps: [(stored: Int, holes: Int, received: Int)] = [
            (0, 3_000, 0), (0, 3_000, 800), (1_000, 2_000, 0), (900, 2_100, 100), (1_500, 1_500, 1_000), (3_000, 0, 0),
        ]
        for step in steps {
            let report = progress.update(
                storedCharacters: step.stored, holeCharacters: step.holes,
                inFlight: step.received > 0 ? [flight(1_000, received: step.received, expected: 1_000)] : [])
            #expect(report.completed >= last)
            #expect(report.total >= report.completed)
            last = report.completed
        }
        #expect(progress.reportedCompleted == 3_000 && progress.reportedTotal == 3_000)
    }

    @Test func aDownloadJoiningRaisesTheTotal() {
        var progress = DownloadProgress()
        _ = progress.update(storedCharacters: 500, holeCharacters: 500)
        let joined = progress.update(storedCharacters: 500, holeCharacters: 2_500)
        #expect(joined == (500, 3_000))
    }
}
