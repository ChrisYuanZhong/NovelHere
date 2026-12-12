import Foundation
import Testing
@testable import EPUBImport

/// Selectors: what is parsed, what is dropped, specificity and matching.
@Suite struct CSSSelectorTests {
    private func selectors(_ text: String) -> [CSSSelector]? {
        CSSSelectorParser.parseList(CSSTokenizer.tokenize(text)[...])
    }

    private func element(
        _ name: String, id: String? = nil, classes: String = "", attributes: [(String, String)] = [],
        first: Bool = true, last: Bool = true
    ) -> CSSElement {
        var element = CSSElement(name: name, id: id, classes: classes.split(separator: " "))
        element.attributes = attributes.map { (name: $0.0, value: $0.1) }
        element.isFirstChild = first
        element.isLastChild = last
        return element
    }

    private func matches(_ selector: String, _ path: [CSSElement]) -> Bool {
        guard let list = selectors(selector), let first = list.first else { return false }
        return first.matches(path)
    }

    @Test func specificityCountsIdsClassesAndTypes() throws {
        let list = try #require(selectors("p, .a, #b, div p.c, ul li:first-child, a[href], *, :not(#x) span"))
        #expect(list.map(\.specificity) == [
            1, 1000, 1_000_000, 1002, 1002, 1001, 0, 1_000_001,
        ])
    }

    @Test func unsupportedSelectorsAreDroppedAndTheirListKept() throws {
        let list = try #require(selectors("p:hover, p::before, p:before, h1 + p, h1 ~ p, ns|p, p:nth-child(2), .kept"))
        #expect(list.count == 1)
        #expect(list.first?.subject.classes == ["kept"])
    }

    @Test func invalidSelectorsDropTheWholeRule() {
        #expect(selectors("p, .") == nil)
        #expect(selectors("p:no-such-thing, .a") == nil)
        #expect(selectors("> p") == nil)
        #expect(selectors("p >") == nil)
        #expect(selectors("#1abc") == nil)
        #expect(selectors("") == nil)
        #expect(selectors("a[=x]") == nil)
    }

    @Test func typeNamesAreCaseInsensitiveAndClassesAndIdsAreNot() {
        #expect(matches("P", [element("p")]))
        #expect(matches(".Note", [element("p", classes: "Note")]))
        #expect(!matches(".note", [element("p", classes: "Note")]))
        #expect(!matches("#Top", [element("p", id: "top")]))
        #expect(matches("#top", [element("p", id: "top")]))
    }

    @Test func compoundSelectorsNeedEveryPart() {
        let paragraph = element("p", id: "x", classes: "a b")
        #expect(matches("p.a.b#x", [paragraph]))
        #expect(!matches("p.a.c", [paragraph]))
        #expect(!matches("div.a", [paragraph]))
        #expect(matches("*.b", [paragraph]))
    }

    @Test func descendantAndChildCombinators() {
        let path = [element("html"), element("body"), element("div", classes: "song"), element("span"), element("p")]
        #expect(matches(".song p", path))
        #expect(matches("body .song span p", path))
        #expect(matches("span > p", path))
        #expect(!matches(".song > p", path))
        #expect(matches(".song > span > p", path))
        #expect(!matches("p .song", path))
        #expect(matches("html p", path))
    }

    @Test func attributeSelectors() {
        let link = element("a", attributes: [("href", "#note1"), ("class", "noteref x"), ("lang", "zh-CN")])
        #expect(matches("a[href]", [link]))
        #expect(matches("a[HREF]", [link]))
        #expect(matches("a[href='#note1']", [link]))
        #expect(!matches("a[href='#note2']", [link]))
        #expect(matches("[class~=noteref]", [link]))
        #expect(matches("[lang|=zh]", [link]))
        #expect(matches("[href^='#']", [link]))
        #expect(matches("[href$=e1]", [link]))
        #expect(matches("[href*=ote]", [link]))
        #expect(matches("[lang='ZH-cn' i]", [link]))
        #expect(!matches("[lang='ZH-cn']", [link]))
        #expect(!matches("[title]", [link]))
        // Code points, not canonical equivalents; `i` folds ASCII only.
        let accented = element("p", attributes: [("title", "caf\u{E9} \u{C9}T\u{C9}"), ("lang", "")])
        #expect(matches("[title*='caf\u{E9}']", [accented]))
        #expect(!matches("[title*='cafe\u{301}']", [accented]))
        #expect(!matches("[title~='\u{E9}t\u{E9}' i]", [accented]))
        #expect(matches("[title~='\u{C9}t\u{C9}' i]", [accented]))
        #expect(matches("[lang|='']", [accented]))
        #expect(!matches("[title~='caf\u{E9} x']", [accented]))
        #expect(!matches("[title*='']", [accented]))
    }

    @Test func longValuesAreBounded() throws {
        // A selector value past `maxValueLength` drops the selector, not the rule.
        let long = String(repeating: "x", count: CSSAttributeSelector.maxValueLength + 1)
        #expect(selectors("[title*='\(long)'], p")?.count == 1)
        // An element's value past `maxAttributeValueLength` is there only for `[name]`.
        var element = element("p")
        element.attributes = [(name: "title", value: nil)]
        #expect(matches("[title]", [element]))
        #expect(!matches("[title^='']", [element]))
        // Attribute tests spend the budget by the bytes they compare.
        let value = String(repeating: "ab ", count: 1_000)
        let selector = try #require(selectors("[title*='zz'], [title~='zz']"))
        let path = [self.element("p", attributes: [("title", value)])]
        for each in selector {
            var budget = 10_000
            #expect(!each.matches(path, budget: &budget))
            #expect(budget < 10_000 - 40)
        }
    }

    @Test func structuralPseudoClasses() {
        let first = element("p", first: true, last: false)
        let middle = element("p", first: false, last: false)
        let last = element("p", first: false, last: true)
        #expect(matches("p:first-child", [first]))
        #expect(!matches("p:first-child", [middle]))
        #expect(matches("p:last-child", [last]))
        #expect(!matches("p:only-child", [last]))
        #expect(matches("p:not(.a)", [middle]))
        #expect(!matches("p:not(.a, #b)", [element("p", id: "b")]))
        var root = element("html")
        root.isRoot = true
        #expect(matches(":root", [root]))
        #expect(!matches(":root", [element("html")]))
    }

    @Test func aRuinousSelectorGivesUpInsteadOfStalling() throws {
        // Descendant chains backtrack; deep trees and long chains are cut off by the budget.
        // No <section> above: every way to place the 29 divs among 250 ancestors is tried.
        let chain = "section " + Array(repeating: "div", count: 29).joined(separator: " ") + " p"
        let path = Array(repeating: element("div"), count: 250) + [element("p")]
        let selector = try #require(selectors(chain)?.first)
        let clock = ContinuousClock()
        var matched = true
        let time = clock.measure { matched = selector.matches(path) }
        #expect(!matched)
        #expect(time < .seconds(1))
    }

    @Test func overlongChainsAreDropped() {
        let chain = Array(repeating: "div", count: CSSSelector.maxCompounds + 1).joined(separator: " ")
        #expect(selectors(chain)?.isEmpty == true)
    }
}
