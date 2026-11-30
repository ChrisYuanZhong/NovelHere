import Foundation

/// The regions of Azure Speech with neural text to speech, for the setup's region list
/// (design-2 §7.2). A static table, so the list needs no request and a key is never sent to
/// find a region: 33 regions of the global cloud and 3 of Azure operated by 21Vianet
/// (China), from Microsoft's "Supported regions for Azure Speech" (text to speech tab,
/// dated 2026-11-20) and the Azure China regions page (2026-11-18), as research2-azure
/// §1.1–1.2 lists them. US Government regions (`*.tts.speech.azure.us`) are left out:
/// `AzureVoiceConfig.region(fromHost:)` does not accept their hosts.
///
/// A region the table does not have is entered as "Other Region…": a free-text id, global
/// cloud only (`isValidOtherID`).
public struct AzureRegion: Sendable, Hashable, Identifiable {
    public enum Cloud: String, Sendable, Hashable, CaseIterable {
        /// `{id}.tts.speech.microsoft.com`
        case global
        /// Azure operated by 21Vianet: `{id}.tts.speech.azure.cn`
        case china
    }

    /// The sections of the list, in the list's order.
    public enum Geography: String, Sendable, Hashable, CaseIterable {
        case asiaPacific, unitedStates, europe, canada, southAmerica, africa, middleEast, china

        /// The section's title in English: a catalog key of the app.
        public var name: String {
            switch self {
            case .asiaPacific: "Asia Pacific"
            case .unitedStates: "US"
            case .europe: "Europe"
            case .canada: "Canada"
            case .southAmerica: "South America"
            case .africa: "Africa"
            case .middleEast: "Middle East"
            case .china: "China, operated by 21Vianet"
            }
        }
    }

    /// "eastasia": what the Azure portal shows on the resource's Keys and Endpoint page.
    public let id: String
    /// "East Asia", Microsoft's display name: a catalog key of the app.
    public let name: String
    public let geography: Geography

    public var cloud: Cloud { geography == .china ? .china : .global }

    /// The text-to-speech host of the region.
    public var host: String { AzureVoiceConfig.host(forRegion: id, chinaCloud: cloud == .china) }

    init(_ id: String, _ name: String, _ geography: Geography) {
        self.id = id
        self.name = name
        self.geography = geography
    }

    /// Every region, by geography in `Geography`'s order, then by name.
    public static let all: [AzureRegion] = [
        AzureRegion("australiaeast", "Australia East", .asiaPacific),
        AzureRegion("centralindia", "Central India", .asiaPacific),
        AzureRegion("eastasia", "East Asia", .asiaPacific),
        AzureRegion("japaneast", "Japan East", .asiaPacific),
        AzureRegion("japanwest", "Japan West", .asiaPacific),
        AzureRegion("koreacentral", "Korea Central", .asiaPacific),
        AzureRegion("southeastasia", "Southeast Asia", .asiaPacific),

        AzureRegion("centralus", "Central US", .unitedStates),
        AzureRegion("eastus", "East US", .unitedStates),
        AzureRegion("eastus2", "East US 2", .unitedStates),
        AzureRegion("northcentralus", "North Central US", .unitedStates),
        AzureRegion("southcentralus", "South Central US", .unitedStates),
        AzureRegion("westcentralus", "West Central US", .unitedStates),
        AzureRegion("westus", "West US", .unitedStates),
        AzureRegion("westus2", "West US 2", .unitedStates),
        AzureRegion("westus3", "West US 3", .unitedStates),

        AzureRegion("francecentral", "France Central", .europe),
        AzureRegion("germanywestcentral", "Germany West Central", .europe),
        AzureRegion("italynorth", "Italy North", .europe),
        AzureRegion("northeurope", "North Europe", .europe),
        AzureRegion("norwayeast", "Norway East", .europe),
        AzureRegion("swedencentral", "Sweden Central", .europe),
        AzureRegion("switzerlandnorth", "Switzerland North", .europe),
        AzureRegion("switzerlandwest", "Switzerland West", .europe),
        AzureRegion("uksouth", "UK South", .europe),
        AzureRegion("ukwest", "UK West", .europe),
        AzureRegion("westeurope", "West Europe", .europe),

        AzureRegion("canadacentral", "Canada Central", .canada),
        AzureRegion("canadaeast", "Canada East", .canada),

        AzureRegion("brazilsouth", "Brazil South", .southAmerica),

        AzureRegion("southafricanorth", "South Africa North", .africa),

        AzureRegion("qatarcentral", "Qatar Central", .middleEast),
        AzureRegion("uaenorth", "UAE North", .middleEast),

        AzureRegion("chinaeast2", "China East 2", .china),
        AzureRegion("chinanorth2", "China North 2", .china),
        AzureRegion("chinanorth3", "China North 3", .china),
    ]

    /// The listed region with this id (case and surrounding spaces ignored).
    public static func region(id: String) -> AzureRegion? {
        let id = id.trimmed.lowercased()
        return all.first { $0.id == id }
    }

    /// The listed region of a speech host, if the table has it.
    public static func region(host: String) -> AzureRegion? {
        let host = host.trimmed.lowercased()
        return all.first { $0.host == host }
    }

    /// The pattern a free-text region id must match: lowercase letters and digits, 3 to 30.
    public static let otherIDPattern = "^[a-z0-9]{3,30}$"

    /// True for a text the "Other Region…" field may take (after trimming): lowercase
    /// letters and digits only, 3 to 30 of them, as the Azure portal shows an id.
    public static func isValidOtherID(_ text: String) -> Bool {
        let id = text.trimmed
        return (3...30).contains(id.count) && id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("0"..."9").contains($0)
        }
    }

    /// The host of a free-text region (global cloud only); nil when the id is not valid.
    public static func otherRegionHost(_ text: String) -> String? {
        isValidOtherID(text) ? AzureVoiceConfig.host(forRegion: text.trimmed) : nil
    }
}
