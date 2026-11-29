import Foundation
import Testing
import Listening

/// Placeholder so the test target exists: the module's implementer replaces this file.
@Suite struct ListeningPlaceholderTests {
    @Test func fixturesDirectoryIsBundled() {
        #expect(Bundle.module.url(forResource: "Fixtures", withExtension: nil) != nil)
    }
}
