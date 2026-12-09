import CoreModel
import Foundation
import ListeningContracts
import Testing
@testable import BookLibrary

@Suite struct ImportFailureTests {
    @Test func fixturesDirectoryIsBundled() {
        #expect(Bundle.module.url(forResource: "Fixtures", withExtension: nil) != nil)
    }

    @Test func everyImportErrorHasAFailureForTheUser() {
        let errors: [BookImportError] = [
            .unreadable, .unsupportedFormat, .drmProtected, .passwordProtected, .tooLarge(limitBytes: 32 << 20), .tooLong,
            .malformed("diagnostic text"), .noText, .encodingUndetermined, .chapterOutOfRange(3),
            .resourceNotFound("cover.jpg"),
        ]
        #expect(errors.map(BookImportFailure.init) == [
            .unreadable, .unsupportedFormat, .drmProtected, .passwordProtected, .tooLarge(limitBytes: 32 << 20), .tooLong,
            .corrupt, .noText, .encodingUndetermined, .corrupt, .corrupt,
        ])
    }

    @Test func anImportResultNamesItsBook() {
        let book = BookRecord(
            id: "b", metadata: BookMetadata(title: "t"), format: .txt, sourceFileName: "source.txt", toc: [],
            chapterCount: 1, importedAt: Date(timeIntervalSince1970: 0))
        #expect(ImportResult.imported(book, txtDecoding: nil).book == book)
        #expect(ImportResult.duplicate(of: book).book == book)
    }
}
