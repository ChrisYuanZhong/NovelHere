import Foundation

enum AzureKeyGuide {
    static func url(appLanguage: String = AzureSetupText.appLanguage) -> URL {
        let page = appLanguage.hasPrefix("zh") ? "azure-zh" : "azure"
        return URL(string: "https://chrisyuanzhong.github.io/NovelHere/\(page).html")!
    }
}
