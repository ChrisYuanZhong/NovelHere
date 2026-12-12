import SwiftUI

/// Where Azure setup page 1's How to Get a Key goes (decision 114): this guide in English,
/// and TTS Importer's illustrated guide in Chinese, the owner's choice for Chinese readers.
enum AzureKeyGuide {
    /// TTS Importer's "Azure 创建资源" (yy4382/tts-importer): portal screenshots in Chinese.
    static let chineseGuideURL = URL(string: "https://tts.yfi.moe/help/reg")!

    /// The app's language is Chinese, so the row opens `chineseGuideURL` in Safari.
    static func opensChineseGuide(appLanguage: String = AzureSetupText.appLanguage) -> Bool {
        appLanguage.hasPrefix("zh")
    }
}

/// How to Get a Key (decision 114): from an Azure account to a key of a Speech resource on
/// Microsoft's Free (F0) tier, the steps no public English page covered without being
/// written for another app. English only, so its words are verbatim and not in the string
/// catalog: in Chinese the row opens `AzureKeyGuide.chineseGuideURL` instead.
///
/// Written 2026-12-10 from Microsoft's pages (the Speech pricing and quota pages, the Azure
/// account FAQ, the upgrade page) and the portal as guides of November 2026 show it, then
/// checked by a fact, a first-reader and a wording review. Microsoft's own quickstarts now
/// link a Microsoft Foundry resource, which has no Free (F0) tier, hence step 2's warning.
/// No promise that F0 is "never charged" (Microsoft doesn't say so); no Chinese-counts-as-two
/// (the app counts each character once, decision 98).
struct AzureKeyGuideView: View {
    var body: some View {
        List {
            Section {
                Text(verbatim: "Azure voices in NovelHere use a key from your own Microsoft Azure account. These steps create a Speech resource on Microsoft's Free (F0) tier and bring its key and region to NovelHere.")
            }

            step("1. Create an Azure Account") {
                Text(verbatim: "Sign up on Microsoft's Azure account page with a Microsoft account. Either of its two options works: with Try Azure for free, upgrade to pay-as-you-go within 30 days, or Azure turns the account off and the key stops working; with Pay as you go, there's nothing to upgrade later, and a Free (F0) resource costs nothing on it. If Azure asks for a support plan, choose the one with no monthly fee.")
                Text(verbatim: "Azure confirms who you are with a phone number and a credit or debit card, not a prepaid one (only a credit card in Hong Kong and Brazil). Full-time university students can use Azure for Students with a school email instead, without a card.")
                link("Azure Account Page", "https://azure.microsoft.com/pricing/purchase-options/azure-account")
            }

            step("2. Create a Speech Resource") {
                Text(verbatim: "In the Azure portal, select Create a resource and search for Speech. Open the Speech result published by Microsoft, then select Create. If the portal isn't in English, choose English in the portal's own settings (the gear at its top right → Language + region), so the names here match.")
                Text(verbatim: "The search also lists Microsoft Foundry. Pass it by: it has no Free (F0) tier, so everything it reads is billed. Speech's own pages may mention Foundry Tools, which is fine.")
                link("Azure Portal", "https://portal.azure.com")
            }

            step("3. Choose the Pricing Tier") {
                Text(verbatim: "Leave Subscription as it is. Under Resource group, select Create new and type any name. Choose a region near you, and type a name for the resource. Set Pricing tier to Free F0. Select Review + create, and when the check passes, select Create.")
                Text(verbatim: "Can't pick Free F0? The subscription's one Free (F0) Speech resource already exists: find it under All resources and use its key. A resource deleted in the last 48 hours still holds that place; recover or purge it under Manage deleted resources (search the portal for Speech services), or wait two days.")
                Text(verbatim: "With Azure for Students, if the check fails over the region (RequestDisallowedByAzure), choose another region: student subscriptions allow only a few.")
            }

            step("4. Copy the Key and Region") {
                Text(verbatim: "When the deployment is complete, select Go to resource, then choose Resource Management → Keys and Endpoint in the menu. Either of the two keys works; copy KEY 1. Location/Region on the same page is the region's short name, such as eastus.")
                Text(verbatim: "In NovelHere, choose that region and paste the key; the endpoint isn't needed. A key copied on a Mac signed in to the same Apple Account pastes here through Universal Clipboard.")
            }

            step("Monthly Allowance") {
                Text(verbatim: "The Free (F0) tier's monthly allowance is 500,000 characters, and spaces, punctuation and voice settings such as speed count too. The voice's page in NovelHere shows how many characters NovelHere has sent with its key.")
                Text(verbatim: "Free (F0) has no way to buy extra characters. When the 500,000 run out, Azure turns the key away until the next month begins, and NovelHere reads with the next voice in your list, or with an on-device voice if this is your only one. More characters would take the paid Standard (S0) tier.")
            }

            step("Keep the Key Private") {
                Text(verbatim: "The key works for whoever has it, and what they read comes out of your allowance. NovelHere keeps it in the Keychain on this device. If someone else gets it, regenerate it on the Keys and Endpoint page, then add the voice again with the new key.")
            }

            Section {
            } footer: {
                Text(verbatim: "Written in December 2026. Azure's pages change from time to time, so some names may differ a little.")
            }
        }
        .navigationTitle("How to Get a Key")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func step(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        Section {
            content()
        } header: {
            Text(verbatim: title)
        }
    }

    private func link(_ title: String, _ address: String) -> some View {
        Link(destination: URL(string: address)!) {
            Label {
                Text(verbatim: title)
            } icon: {
                Image(systemName: "arrow.up.forward.app")
            }
        }
    }
}

#Preview {
    NavigationStack { AzureKeyGuideView() }
}
