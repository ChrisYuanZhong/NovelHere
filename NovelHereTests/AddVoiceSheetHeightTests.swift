import CoreGraphics
import Testing
@testable import NovelHere

/// The small Add Voice sheet's height, from its list as laid out (`CloudProviderList.fit`).
struct AddVoiceSheetHeightTests {
    private let container = CGSize(width: 390, height: 220)

    @Test func theSheetIsAsTallAsTheListAndItsBar() {
        #expect(CloudProviderList.fit(content: 200.3, topInset: 60, container: container) == 261)
    }

    @Test func aLayoutThatIsNotYetTheListsIsNoMeasurement() {
        #expect(CloudProviderList.fit(content: 0, topInset: 60, container: container) == nil)
        #expect(CloudProviderList.fit(content: 200, topInset: 0, container: container) == nil)
        #expect(CloudProviderList.fit(content: 200, topInset: 60, container: .zero) == nil)
    }
}
