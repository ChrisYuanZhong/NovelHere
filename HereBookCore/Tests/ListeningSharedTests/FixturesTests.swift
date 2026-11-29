import Foundation
import Testing

@Suite struct ListeningSharedFixturesTests {
    @Test func fixturesDirectoryIsBundled() {
        #expect(Bundle.module.url(forResource: "Fixtures", withExtension: nil) != nil)
    }
}
