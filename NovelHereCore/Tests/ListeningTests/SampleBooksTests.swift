import CoreModel
import Foundation
import Testing
@testable import Listening

/// Decisions 116 and 122: the books of a fresh install (the sample books and a tutorial) are
/// added once per library, at a fresh install, and never again: not to a library that has
/// books, not after they are deleted, not twice.
@MainActor
@Suite(.serialized)
struct SampleBooksTests {
    /// The books a fresh install adds, as committed and bundled with the app, in the app's
    /// import order (`AppModel.sampleBookNames`, checked by the app's `SampleBookFilesTests`).
    struct Install: Sendable, CustomStringConvertible {
        var localization: String
        var files: [String]
        /// The books' titles, in import order.
        var titles: [String]

        var description: String { localization }

        var urls: [URL] {
            files.map {
                TestContent.repository.appendingPathComponent("NovelHere/SampleBooks").appendingPathComponent($0)
            }
        }
    }

    nonisolated static let installs = [
        Install(
            localization: "en", files: ["AliceInWonderland.epub", "NovelHereTutorial.epub"],
            titles: ["Alice’s Adventures in Wonderland (Sample)", "Tutorial"]),
        Install(
            localization: "zh-Hans",
            files: ["AliceInWonderland.epub", "JourneyToTheWest.epub", "NovelHereTutorial-zh-Hans.epub"],
            titles: ["Alice’s Adventures in Wonderland (Sample)", "西游记（节选）", "使用指南"]),
    ]
    /// The install with the most books.
    nonisolated static let chinese = installs[1]

    /// What the app does after a launch (`AppModel.launch`): asks, and imports the install's
    /// books through the usual import when the answer is yes. Returns the answer.
    private func launchAsTheAppDoes(_ rig: ServicesRig, install: Install = SampleBooksTests.chinese) async throws -> Bool {
        try await rig.launch(consenting: false)
        let adds = await rig.services.claimSampleBooks()
        if adds {
            for file in install.urls {
                // As on a device, each import has its own time, so "imported last, shown
                // first" rests on the import times the library's orders use, not a tie-break.
                rig.dates.advance(by: 1)
                _ = try await rig.services.importBook(from: file)
            }
        }
        await rig.settle()
        return adds
    }

    /// The shelf's titles, the most recently imported first.
    private func titles(_ rig: ServicesRig) async -> [String] {
        await rig.services.currentBooks()?.map(\.metadata.title) ?? []
    }

    @Test(arguments: installs)
    func aFreshInstallAddsThem(_ install: Install) async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        #expect(try await launchAsTheAppDoes(rig, install: install))
        // The tutorial, imported last, comes first.
        #expect(await titles(rig) == Array(install.titles.reversed()))
        // None is taken for an earlier version of another, so no replacement question.
        for book in await rig.services.currentBooks() ?? [] {
            #expect(await rig.services.earlierVersion(of: book) == nil, "\(book.metadata.title)")
        }
    }

    @Test func aRelaunchDoesNotAddThemAgain() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        #expect(try await launchAsTheAppDoes(rig))
        for _ in 0..<2 {
            let next = rig.relaunched()
            #expect(try await launchAsTheAppDoes(next) == false)
            #expect(await titles(next).count == Self.chinese.files.count)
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
