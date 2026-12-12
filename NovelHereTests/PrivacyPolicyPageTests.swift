import Foundation
import Testing
@testable import NovelHere

/// PLAN M9: the public page `docs/privacy.html` says word for word what 隐私政策 says, in
/// English and Simplified Chinese, with the one effective date; and Contact Support's
/// message is addressed and titled as it should be.
struct PrivacyPolicyPageTests {
    static let english = Locale(identifier: "en_US")
    static let chinese = Locale(identifier: "zh-Hans")

    /// The page's text in `docs/`, next to the app's sources.
    private static func page() throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("docs/privacy.html"), encoding: .utf8)
    }

    /// The headings, paragraphs and list items of the page's section `id`, in order, as text.
    private static func blocks(of id: String, in page: String) throws -> [String] {
        let start = try #require(page.range(of: "<section id=\"\(id)\""))
        let end = try #require(page.range(of: "</section>", range: start.upperBound..<page.endIndex))
        let section = String(page[start.upperBound..<end.lowerBound])
        let element = try NSRegularExpression(pattern: "<(h2|p|li)\\b[^>]*>(.*?)</\\1>", options: .dotMatchesLineSeparators)
        let tag = try NSRegularExpression(pattern: "<[^>]+>")
        let range = NSRange(section.startIndex..., in: section)
        return element.matches(in: section, range: range).map { match in
            let inner = (section as NSString).substring(with: match.range(at: 2))
            let text = tag.stringByReplacingMatches(
                in: inner, range: NSRange(inner.startIndex..., in: inner), withTemplate: "")
            return text
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&amp;", with: "&")
        }
    }

    /// What 隐私政策 shows in `locale`, in order: the effective date, then each heading and
    /// its paragraphs and items, the address last.
    private static func appBlocks(_ locale: Locale) -> [String] {
        var blocks = [PrivacyPolicyText.effectiveLine(locale: locale)]
        for section in PrivacyPolicyText.sections(locale: locale) {
            blocks.append(section.heading)
            for block in section.blocks {
                switch block {
                case .paragraph(let text), .bullet(let text): blocks.append(text)
                }
            }
            if section.id == PrivacyPolicyText.contactSectionID { blocks.append(SupportContact.email) }
        }
        return blocks
    }

    @Test func theEffectiveDateIsOneMonth() {
        #expect(PrivacyPolicyText.effectiveLine(locale: Self.english) == "Effective: December 2026")
        #expect(PrivacyPolicyText.effectiveLine(locale: Self.chinese) == "生效日期：2026年12月")
    }

    @Test func thePublicPageHasTheAppsTextInBothLanguages() throws {
        let page = try Self.page()
        let english = Self.appBlocks(Self.english)
        let chinese = Self.appBlocks(Self.chinese)
        #expect(try Self.blocks(of: "en", in: page) == english)
        #expect(try Self.blocks(of: "zh", in: page) == chinese)
        // Every string is translated: no Chinese block is the English one.
        #expect(Set(english).intersection(chinese) == [SupportContact.email])
        #expect(page.contains("href=\"mailto:\(SupportContact.email)\""))
    }

    @Test func contactSupportAddressesTheDeveloperWithTheVersion() throws {
        let subject = SupportContact.subject(version: "1.0 (7)")
        #expect(subject == "NovelHere Support, version 1.0 (7)")
        let url = try #require(SupportContact.mailURL(subject: subject))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "mailto")
        #expect(components.path == SupportContact.email)
        #expect(components.queryItems == [URLQueryItem(name: "subject", value: subject)])
        #expect(url.absoluteString.contains(" ") == false)
        #expect(SupportContact.mailURL()?.absoluteString == "mailto:\(SupportContact.email)")
    }
}
