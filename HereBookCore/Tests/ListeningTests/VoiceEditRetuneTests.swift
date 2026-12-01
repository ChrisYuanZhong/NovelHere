import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Testing
import TTSConfig
@testable import Listening
@testable import ListeningCoordinator
@testable import ListeningScheduler

/// design-2 §8.3 as requests-6 §5.6 orders it: an audio-affecting edit of the voice playing
/// is written, the configs pushed with a raised revision, then the coordinator told; the
/// scheduler plans nothing until the configs and the coordinator's demand carry the same
/// config revision, whichever arrives first. The current sentence starts again from its
/// beginning with the new voice (decision 50), bought with the ladder 20 → first → later.
/// A speed-only edit counts and restarts once. A row that can't be written still releases
/// the hold, and an edit of a voice that isn't playing makes no ladder.
@MainActor @Suite(.serialized, .timeLimit(.minutes(3))) struct VoiceEditRetuneTests {
    /// Playing the test book with the test config's voice, the first pieces stored.
    static func playing() async throws -> (ServicesRig, BookRecord) {
        let rig = ServicesRig()
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 15)
        #expect(rig.snapshot.state == .playing)
        return (rig, book)
    }

    /// How many times the sentence playing has restarted: one `retuneAnchored` stage each.
    static func restarts(_ rig: ServicesRig) async throws -> Int {
        try await StartupTraceTests.traces(rig).filter { $0.stage == .retuneAnchored }.count
    }

    /// The TTS text of the sentence playing now.
    static func playingText(_ rig: ServicesRig, book: BookRecord) async throws -> String {
        let sentence = try #require(rig.snapshot.sentence)
        return try await rig.chapter(sentence.chapterIndex, of: book.id).sentences[sentence.sentenceIndex].ttsText
    }

    /// The requests sent after `index` made with pitch +10%.
    static func newVoiceRequests(_ rig: ServicesRig, after index: Int) -> [ScriptedCloud.Sent] {
        rig.cloud.requests.dropFirst(index).filter { $0.request.config.pitch == "+10%" }
    }

    /// The ladder: the first new request is the sentence that was playing at the edit, from
    /// its beginning, alone (the 20-character step, one whole sentence), the second the
    /// first request size.
    static func expectLadder(_ requests: [ScriptedCloud.Sent], playing: String) {
        #expect(requests.count >= 2)
        guard requests.count >= 2 else { return }
        #expect(
            requests[0].request.text.contains(playing),
            "the sentence playing starts again: \(playing.count) \(playing.prefix(12)) | \(requests.map { "\($0.request.text.count) \($0.request.text.prefix(12))" })")
        #expect(requests[0].request.text.count <= RequestSize.longestSentenceCharacters)
        #expect(
            requests[1].request.text.count <= FirstRequestSize.defaultCharacters + RequestSize.longestSentenceCharacters,
            "\(requests.map(\.request.text.count))")
    }

    /// The facade's own order: the row, the push, then the restart.
    @Test func anEditOfThePlayingVoiceRetunesWithTheLadder() async throws {
        let (rig, book) = try await Self.playing()
        defer { rig.removeFiles() }
        let before = rig.cloud.requests.count
        let playing = try await Self.playingText(rig, book: book)
        let restarts = try await Self.restarts(rig)

        let result = try await rig.services.updateAzureVoice(id: TestContent.configID, .pitch(percent: 10))
        #expect(result.affectsAudio)
        await rig.settle()
        #expect(try await Self.restarts(rig) == restarts + 1)
        #expect(rig.services.configRevision == 1)
        #expect(await rig.services.scheduler.configsRevision == 1)
        #expect(await rig.services.scheduler.demand.configRevision == 1)
        #expect(await rig.services.scheduler.demand.ramp?.isRetune == true)

        await rig.run(for: 25)
        let sent = Self.newVoiceRequests(rig, after: before)
        Self.expectLadder(sent, playing: playing)
        // Nothing of the old voice is started after the edit.
        #expect(rig.cloud.requests.dropFirst(before).allSatisfy { $0.request.config.pitch == "+10%" })
        #expect(try rig.storeProblems() == [])
    }

    /// The editor's draft (decision 46): several audio-affecting changes saved at once make
    /// one revision and one ladder.
    @Test func aDraftOfSeveralChangesRetunesOnce() async throws {
        let (rig, book) = try await Self.playing()
        defer { rig.removeFiles() }
        let before = rig.cloud.requests.count
        let playing = try await Self.playingText(rig, book: book)

        let changes = AzureVoiceChanges(
            edits: [.pitch(percent: 10), .outputFormat("audio-24khz-96kbitrate-mono-mp3")], requestSize: 600)
        let result = try await rig.services.saveAzureVoice(id: TestContent.configID, changes)
        #expect(result.affectsAudio)
        await rig.settle()
        #expect(rig.services.configRevision == 1)
        #expect(await rig.services.scheduler.configsRevision == 1)
        #expect(await rig.services.scheduler.demand.configRevision == 1)
        #expect(await rig.services.scheduler.demand.ramp?.isRetune == true)

        await rig.run(for: 25)
        let sent = Self.newVoiceRequests(rig, after: before)
        Self.expectLadder(sent, playing: playing)
        #expect(sent.allSatisfy { $0.request.config.outputFormat == "audio-24khz-96kbitrate-mono-mp3" })
        #expect(rig.cloud.requests.dropFirst(before).allSatisfy { $0.request.config.pitch == "+10%" })
        #expect(try rig.storeProblems() == [])
    }

    /// The push first (the facade's order since requests-6): the scheduler holds until the
    /// coordinator's demand carries the revision, then buys with the ladder all the same.
    @Test func theConfigsArrivingFirstAreHeldUntilTheAnchor() async throws {
        let (rig, book) = try await Self.playing()
        defer { rig.removeFiles() }
        let services = rig.services!
        let playing = try await Self.playingText(rig, book: book)

        // Step 3 before step 2: the edited row and the configs with the new revision.
        services.configRevision += 1
        let revision = services.configRevision
        var row = try #require(try await rig.database.cloudConfigs.config(id: TestContent.configID))
        var azure = try #require(StoredConfigShape(row).azure)
        azure.pitch = "+10%"
        row.storedJSON = azure.makeIReadNoteJSON(name: row.name, secret: nil, id: row.id)
        try await rig.database.cloudConfigs.update(row)
        await services.pushConfigs()
        await rig.settle()
        #expect(await services.scheduler.configsRevision == revision)
        #expect(await services.scheduler.demand.configRevision == revision - 1)
        let held = rig.cloud.requests.count
        // The two messages are milliseconds apart in the app: the scheduler's passes in
        // between plan nothing.
        await services.scheduler.runDueWork()
        await rig.settle()
        #expect(rig.cloud.requests.count == held, "nothing planned while the revisions differ")

        await services.coordinator.retune(.voiceEdit(configID: TestContent.configID, revision: revision))
        await rig.settle()
        #expect(await services.scheduler.demand.configRevision == revision)
        await rig.run(for: 25)
        Self.expectLadder(Self.newVoiceRequests(rig, after: held), playing: playing)
    }

    /// A row that could not be written: the unchanged configs are pushed with the new
    /// revision, and planning goes on with the old voice.
    @Test func aFailedWriteStillReleasesTheHold() async throws {
        let (rig, _) = try await Self.playing()
        defer { rig.removeFiles() }
        let services = rig.services!
        services.configRevision += 1
        await services.coordinator.retune(.voiceEdit(configID: TestContent.configID, revision: services.configRevision))
        await rig.settle()
        #expect(await services.scheduler.demand.configRevision == 1)
        #expect(await services.scheduler.configsRevision == 0)
        let held = rig.cloud.requests.count
        await rig.run(for: 3)
        #expect(rig.cloud.requests.count == held)

        // What `updateAzureVoice` does when the write throws.
        await services.pushConfigs()
        await rig.settle()
        #expect(await services.scheduler.configsRevision == 1)
        await rig.run(for: 20)
        let after = rig.cloud.requests.dropFirst(held)
        #expect(!after.isEmpty, "planning goes on")
        #expect(after.allSatisfy { $0.request.config.pitch == nil })
    }

    /// Another config's voice changed: the revision still meets, but nothing is retuned.
    @Test func anEditOfAVoiceThatIsNotPlayingMakesNoLadder() async throws {
        let (rig, _) = try await Self.playing()
        defer { rig.removeFiles() }
        let other = try String(contentsOf: TestContent.configFile, encoding: .utf8)
            .replacingOccurrences(of: TestContent.configID, with: "second")
            .replacingOccurrences(of: "zh-CN-XiaoxiaoNeural", with: "zh-CN-YunxiNeural")
        try await rig.services.commitConfigImport(try rig.services.previewConfigImport(json: Data(other.utf8)))
        await rig.settle()
        let before = rig.cloud.requests.count
        let result = try await rig.services.updateAzureVoice(id: "second", .pitch(percent: 10))
        #expect(result.affectsAudio)
        await rig.settle()
        #expect(rig.services.coordinator.lastRestart == nil)
        #expect(await rig.services.scheduler.demand.ramp?.isRetune != true)
        #expect(await rig.services.scheduler.demand.configRevision == rig.services.scheduler.configsRevision)
        await rig.run(for: 20)
        let after = rig.cloud.requests.dropFirst(before)
        #expect(after.allSatisfy { $0.request.config.voice == "zh-CN-XiaoxiaoNeural" && $0.request.config.pitch == nil })
        #expect(rig.snapshot.state == .playing)
    }

    /// A speed-only edit (requests-6 decision 49) makes new audio: the revision is raised,
    /// the configs are pushed with it, and the sentence playing starts again once, at the
    /// new speed, with the ladder.
    @Test func aSpeedOnlyEditRestartsOnce() async throws {
        let (rig, book) = try await Self.playing()
        defer { rig.removeFiles() }
        let before = rig.cloud.requests.count
        let playing = try await Self.playingText(rig, book: book)
        let restarts = try await Self.restarts(rig)

        let result = try await rig.services.saveAzureVoice(id: TestContent.configID, AzureVoiceChanges(speed: 1.5))
        #expect(result.affectsAudio)
        #expect(result.earlierVoice == nil, "a speed is no other voice: nothing to ask about")
        await rig.settle()
        #expect(try await Self.restarts(rig) == restarts + 1, "the speeds' push and the retune restart once")
        #expect(rig.services.configRevision == 1)
        #expect(await rig.services.scheduler.configsRevision == 1)
        #expect(await rig.services.scheduler.demand.configRevision == 1)
        #expect(await rig.services.scheduler.demand.speeds[TestContent.configID] == 1.5)
        #expect(try await rig.database.cloudConfigs.config(id: TestContent.configID)?.speed == 1.5)
        #expect(rig.snapshot.rate == 1.5)

        await rig.run(for: 25)
        let sent = rig.cloud.requests.dropFirst(before)
        #expect(!sent.isEmpty)
        #expect(sent.allSatisfy { $0.request.config.serverRate == PlaybackRate.ssmlRate(1.5) })
        Self.expectLadder(Array(sent), playing: playing)
    }
}
