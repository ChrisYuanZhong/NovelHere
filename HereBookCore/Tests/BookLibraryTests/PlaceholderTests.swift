import Foundation
import Testing
import BookLibrary

/// Placeholder so the test target exists: the module's implementer replaces this file.
@Suite struct BookLibraryPlaceholderTests {
    @Test func fixturesDirectoryIsBundled() {
        #expect(Bundle.module.url(forResource: "Fixtures", withExtension: nil) != nil)
    }
}
