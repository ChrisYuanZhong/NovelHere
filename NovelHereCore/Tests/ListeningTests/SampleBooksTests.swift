import CoreModel
import Foundation
import Testing
@testable import Listening

/// Decision 116: the two sample books are added once per library, at a fresh install, and
/// never again: not to a library that has books, not after they are deleted, not twice.
@MainActor
@Suite(.serialized)
struct SampleBooksTests {
    /// The books as committed and bundled with the app.
    static let files = ["AesopsFables.epub", "ZhuZiqingEssays.epub"].map {
        TestContent.repository.appendingPathComponent("NovelHere/SampleBooks").appendingPathComponent($0)
    }
    static let titles: Set<String> = ["Aesop's Fables", "朱自清散文两篇"]

    /// What the app does after a launch (`AppModel.launch`): asks, and imports both through
    /// the usual import when the answer is yes. Returns the answer.
    private func launchAsTheAppDoes(_ rig: ServicesRig) async throws -> Bool {
        try await rig.launch(consenting: false)
        let adds = await rig.services.claimSampleBooks()
        if adds {
            for file in Self.files {
                _ = try await rig.services.importBook(from: file)
            }
        }
        await rig.settle()
        return adds
    }

    private func titles(_ rig: ServicesRig) async -> [String] {
        await rig.services.currentBooks()?.map(\.metadata.title) ?? []
    }

    @Test func aFreshInstallAddsBoth() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        #expect(try await launchAsTheAppDoes(rig))
        let titles = await titles(rig)
        #expect(titles.count == 2)
        #expect(Set(titles) == Self.titles)
    }

    @Test func aRelaunchDoesNotAddThemAgain() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        #expect(try await launchAsTheAppDoes(rig))
        for _ in 0..<2 {
            let next = rig.relaunched()
            #expect(try await launchAsTheAppDoes(next) == false)
            #expect(await titles(next).count == 2)
        }
    }

    @Test func deletingThemDoesNotBringThemBack() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        #expect(try await launchAsTheAppDoes(rig))
        for book in await rig.services.currentBooks() ?? [] {
            try await rig.services.deleteBook(id: book.id)
        }
        #expect(await titles(rig).isEmpty)

        let next = rig.relaunched()
        #expect(try await launchAsTheAppDoes(next) == false)
        #expect(await titles(next).isEmpty)
    }

    @Test func aLibraryWithBooksGetsNoneThenOrLater() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch(consenting: false)
        let own = try await rig.importBook()
        #expect(await rig.services.claimSampleBooks() == false)
        #expect(await titles(rig) == [own.metadata.title])

        // Asked once: a library emptied later still gets none.
        try await rig.services.deleteBook(id: own.id)
        let next = rig.relaunched()
        #expect(try await launchAsTheAppDoes(next) == false)
        #expect(await titles(next).isEmpty)
    }
}
