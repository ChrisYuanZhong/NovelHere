import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import Storage
import Testing
@testable import Listening

/// Where the owner's test EPUB is: the environment variable `NOVELHERE_TEST_EPUB`, or the key
/// "testEPUB" of the gitignored `TestFixtures/paths.local.json`. The book is copyrighted:
/// it is read at run time only, and nothing of its text is printed or kept.
enum LocalTestBook {
    static let path: String? = {
        if let value = ProcessInfo.processInfo.environment["NOVELHERE_TEST_EPUB"], !value.isEmpty {
            return NSString(string: value).expandingTildeInPath
        }
        let file = TestContent.repository.appendingPathComponent("TestFixtures/paths.local.json")
        guard let data = try? Data(contentsOf: file),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = object["testEPUB"] as? String, !value.isEmpty
        else { return nil }
        return NSString(string: value).expandingTildeInPath
    }()

    static var isAvailable: Bool {
        path.map { FileManager.default.isReadableFile(atPath: $0) } ?? false
    }

    static var url: URL { URL(fileURLWithPath: path ?? "") }
}

/// The test book through the facade, network scripted: import, open from the start with
/// front matter passed over, the first pieces planned at its first spoken sentence.
@MainActor @Suite(.serialized) struct RealBookTests {
    @Test(.enabled(if: LocalTestBook.isAvailable))
    func theTestBookImportsOpensAndPlansItsFirstPieces() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        let wall = ContinuousClock()
        try await rig.launch()
        try await rig.importConfig()
        try await rig.services.update(ListeningSettings.skipsFrontMatter, to: true)

        let importStart = wall.now
        let book = try await rig.services.importBook(from: LocalTestBook.url).book
        let importTime = wall.now - importStart
        let outline = try await rig.services.library.outline(bookID: book.id)
        let first = try #require(outline.firstChapterToListen(skippingFrontMatter: true))
        #expect(outline.chapters.prefix(first).allSatisfy { $0.isFrontMatter })
        #expect(first > 0)

        let openStart = wall.now
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        await rig.settle()
        let openTime = wall.now - openStart
        #expect(rig.snapshot.chapterIndex == first)
        #expect(rig.snapshot.state == .paused)
        #expect(rig.nowPlaying.infos.last?.coverImageURL != nil)

        let playStart = wall.now
        #expect(try await rig.services.coordinator.play() == .waitingForCloud)
        let listeningStart = rig.clock.now()
        let toPlaying = await rig.run(until: { rig.snapshot.state == .playing }, limit: 5, step: 0.05)
            ? rig.clock.now() - listeningStart : .nan
        await rig.run(until: { rig.cloud.requests.count >= 2 }, limit: 15)
        let toFirstRequest = (rig.cloud.requests.first?.at ?? .nan) - listeningStart
        let playTime = wall.now - playStart
        let chapter = try await rig.chapter(first, of: book.id)
        let spoken = try #require(chapter.sentences(speakingTitle: true).first { !$0.isSkipped })
        #expect(rig.cloud.requests.first?.request.text.hasPrefix(spoken.ttsText) == true)
        #expect(rig.cloud.requests.count >= 2)
        #expect(try rig.storeProblems() == [])
        print(
            "[RealBook facade] chapters \(book.chapterCount), first chapter to listen \(first);",
            "import \(importTime), open \(openTime);",
            "listening clock: first request after \(toFirstRequest) s, playing after \(toPlaying) s;",
            "requests \(rig.cloud.requests.map(\.request.text.count)) characters,",
            "wall time for play and \(Int(rig.clock.now() - listeningStart)) s of listening: \(playTime)")
    }
}
