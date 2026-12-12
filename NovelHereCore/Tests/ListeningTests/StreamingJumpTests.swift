import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Playback
import Storage
import Testing
import TTSControl
@testable import Listening
@testable import ListeningCoordinator
@testable import ListeningScheduler

/// A jump ahead into text whose answer is still arriving, through the real modules
/// (decision 85, UPDATE 2; the owner: "do not stop the download and just let user wait"):
/// no new request, nothing canceled, no other request while the listener waits for it, and
/// playback starts at the target once the stream reaches it, never earlier text first. The
/// wait is a wait for the network like any other: the on-device voice takes over after the
/// wait of a jump (When You Play or Jump, decision 84: 10 s, its default, set here too).
@MainActor @Suite(.serialized) struct StreamingJumpTests {
    static let book = (Array(TestContent.paragraphs[1...14]) + Array(TestContent.paragraphs[1...14])).joined(separator: "\n")

    @Test func aJumpIntoTextStillArrivingWaitsForTheStream() async throws {
        let rig = ServicesRig()
        try await rig.launch()
        defer { rig.removeFiles() }
        try await rig.services.update(ListeningSettings.playStartGrace, to: .seconds10)
        for id in try await rig.importConfig() {
            try await rig.services.setConfigRequestSize(600, id: id)
            try await rig.services.setConfigFirstRequestSize(FirstRequestSize.range.upperBound, id: id)
        }
        let book = try await rig.importBook(Self.book)
        rig.cloud.holdAnswers(true)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        #expect(await rig.run(until: { !rig.cloud.requests.isEmpty }, limit: 2))
        // A tenth of the first answer (500 characters, about 100 s) arrives and plays.
        let bytes = AzureAudio.answer(forCharacters: rig.cloud.requests[0].request.text.count).count
        rig.cloud.deliverPart(of: 0, share: 0.1)
        #expect(await rig.run(until: { rig.snapshot.state == .playing }, limit: 10))
        let item = try #require(rig.services.coordinator.queue.first { $0.cloudRun?.layout.isArriving == true })
        let target = try #require(item.sentences.dropLast().last)
        let chapter = try await rig.chapter(0, of: book.id)
        let sent = rig.cloud.requests.count

        // The jump, to a sentence near the end of the answer: the listener waits there.
        try await rig.services.coordinator.seek(
            to: TextPosition(chapterIndex: 0, utf16Offset: chapter.sentences[target.sentenceIndex].sentence.range.lowerBound))
        await rig.run(for: 2, step: 0.25)
        #expect(rig.snapshot.state == .waitingForNetwork)
        #expect(rig.highlights.last == target)
        #expect(rig.services.coordinator.queue.isEmpty)
        #expect(rig.cloud.requests.count == sent)
        #expect(rig.cloud.canceled.isEmpty)
        let heardBefore = rig.highlights.count

        // The rest arrives as Azure sends it (about 20 times as fast as it plays); playback
        // starts at the target, nothing before it.
        var share = 0.1
        while share < 1, rig.snapshot.state != .playing {
            share = min(1, share + 10 * 6_000 / Double(bytes))
            rig.cloud.deliverPart(of: 0, share: share)
            await rig.step(0.5)
        }
        rig.cloud.deliverPart(of: 0, share: 1)
        rig.cloud.endTransfer(of: 0)
        #expect(await rig.run(until: { rig.snapshot.state == .playing }, limit: 10))
        // It starts where a jump into stored audio starts: at the target, or at the start
        // of its unit when the audio confirms no end right before it (the fixture's audio
        // is not the book's text, so here that is known only once the answer is whole).
        let playing = try #require(rig.services.coordinator.queue.first { $0.hasStarted })
        let run = try #require(playing.cloudRun)
        let targetEntry = try #require(playing.sentences.firstIndex(of: target)) + run.plan.firstEntry
        #expect(run.pieceID == item.cloudRun?.pieceID)
        #expect(run.layout.entryPoints[run.plan.firstEntry])
        #expect(!run.layout.entryPoints[(run.plan.firstEntry + 1)..<(targetEntry + 1)].contains(true))
        let start = try #require(playing.sentences.first)
        let after = rig.highlights.dropFirst(heardBefore)
        #expect(after.allSatisfy { $0.sentenceIndex >= start.sentenceIndex }, "\(after.map(\.sentenceIndex))")
        #expect(rig.cloud.canceled.isEmpty)
    }
}
