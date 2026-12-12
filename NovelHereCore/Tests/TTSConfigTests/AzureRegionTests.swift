import Foundation
import Testing
@testable import TTSConfig

/// design-2 §7.2: the region table of the setup's first page.
@Suite struct AzureRegionTests {
    @Test func thirtyThreeGlobalAndThreeChinaRegions() {
        #expect(AzureRegion.all.count == 36)
        #expect(AzureRegion.all.count { $0.cloud == .global } == 33)
        #expect(AzureRegion.all.filter { $0.cloud == .china }.map(\.id) == ["chinaeast2", "chinanorth2", "chinanorth3"])
        #expect(Set(AzureRegion.all.map(\.id)).count == 36)
        #expect(Set(AzureRegion.all.map(\.name)).count == 36)
        #expect(AzureRegion.all.count { $0.geography == .asiaPacific } == 7)
        #expect(AzureRegion.all.count { $0.geography == .unitedStates } == 9)
        #expect(AzureRegion.all.count { $0.geography == .europe } == 11)
        #expect(AzureRegion.all.count { $0.geography == .middleEast } == 2)
    }

    @Test func everyIDIsLowercaseLettersAndDigits() {
        for region in AzureRegion.all {
            #expect(region.id.range(of: "^[a-z0-9]+$", options: .regularExpression) != nil, "\(region.id)")
            #expect(AzureRegion.isValidOtherID(region.id))
        }
    }

    /// Sections by geography in the table's order, rows alphabetical.
    @Test func theOrderOfTheList() {
        let geographies = AzureRegion.all.map(\.geography)
        var sections: [AzureRegion.Geography] = []
        for geography in geographies where sections.last != geography { sections.append(geography) }
        #expect(sections == AzureRegion.Geography.allCases)
        for geography in AzureRegion.Geography.allCases {
            let names = AzureRegion.all.filter { $0.geography == geography }.map(\.name)
            #expect(names == names.sorted())
        }
        #expect(AzureRegion.Geography.allCases.map(\.name).first == "Asia Pacific")
    }

    @Test func hostsByCloud() throws {
        let eastasia = try #require(AzureRegion.region(id: " EastAsia "))
        #expect(eastasia.name == "East Asia")
        #expect(eastasia.host == "eastasia.tts.speech.microsoft.com")
        let china = try #require(AzureRegion.region(id: "chinanorth3"))
        #expect(china.host == "chinanorth3.tts.speech.azure.cn")
        for region in AzureRegion.all {
            // Every host is one the config accepts, and gives its region back.
            #expect(AzureVoiceConfig.region(fromHost: region.host) == region.id)
            #expect(AzureRegion.region(host: region.host) == region)
        }
        #expect(AzureRegion.region(id: "usgovarizona") == nil)
        #expect(AzureRegion.region(host: "usgovarizona.tts.speech.azure.us") == nil)
    }

    @Test(arguments: [
        ("eastasia", true), ("newregion2", true), ("abc", true), (String(repeating: "a", count: 30), true),
        (" westus ", true), ("ab", false), (String(repeating: "a", count: 31), false), ("East Asia", false),
        ("EastAsia", false), ("east-asia", false), ("east_asia", false), ("eastasia.example.com", false),
        ("", false), ("美国东部", false), ("ｅａｓｔ", false),
    ])
    func freeTextValidation(text: String, valid: Bool) {
        #expect(AzureRegion.isValidOtherID(text) == valid)
        #expect((AzureRegion.otherRegionHost(text) != nil) == valid)
        if valid {
            #expect(AzureRegion.otherRegionHost(text) == "\(text.trimmingCharacters(in: .whitespaces)).tts.speech.microsoft.com")
        }
    }
}
