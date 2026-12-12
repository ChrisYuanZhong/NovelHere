import Foundation
import Testing

/// Every sheet, full-screen cover, popover and inspector sets the app's environment objects
/// on its content (`AppEnvironment`): on a Mac a presented view that reads `AppModel`
/// stopped the app without it. Read from the sources beside the tests in the repository
/// (the simulator reads the Mac's files).
struct AppEnvironmentTests {
    @Test func everyPresentationGivesItsContentTheAppsEnvironment() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("NovelHere")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        var count = 0
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            for presentation in PresentedContent.all(in: source) {
                count += 1
                #expect(
                    presentation.content.contains(".withAppEnvironment("),
                    "\(file.lastPathComponent):\(presentation.line) presents content without `.withAppEnvironment(model)`")
            }
        }
        // The 20 presentations of 11 files when this was written: the sources were found.
        #expect(count >= 20)
    }

    @Test func theContentIsTheTrailingClosure() {
        let source = """
            Text("a")
                // .sheet(isPresented: $old) { Old() }
                .sheet(isPresented: Binding(get: { a }, set: { a = $0 }), onDismiss: done) {
                    A(b: { c in c })
                        .withAppEnvironment(model)
                }
                .popover(isPresented: $b, arrowEdge: .bottom) { B() }
            """
        let found = PresentedContent.all(in: source)
        #expect(found.map(\.line) == [3, 7])
        #expect(found.first?.content.contains(".withAppEnvironment(") == true)
        #expect(found.last?.content == " B() ")
    }
}

/// A presentation modifier's content closure in Swift source: what follows the call's
/// arguments, between its braces. Lines that are comments are left out.
private struct PresentedContent {
    let line: Int
    let content: String

    static func all(in source: String) -> [PresentedContent] {
        let lines = source.components(separatedBy: "\n").map { line in
            line.trimmingCharacters(in: .whitespaces).hasPrefix("//") ? "" : line
        }
        let text = Array(lines.joined(separator: "\n"))
        let names = ["sheet", "fullScreenCover", "popover", "inspector"].map { Array(".\($0)(") }
        var found: [PresentedContent] = []
        var index = 0
        while index < text.count {
            guard let name = names.first(where: { text[index...].starts(with: $0) }) else {
                index += 1
                continue
            }
            let line = text[..<index].count { $0 == "\n" } + 1
            // Past the arguments, to the trailing closure.
            guard let arguments = closing(text, from: index + name.count - 1, open: "(", close: ")"),
                  let brace = text[(arguments + 1)...].firstIndex(where: { !$0.isWhitespace }),
                  text[brace] == "{",
                  let end = closing(text, from: brace, open: "{", close: "}")
            else {
                found.append(PresentedContent(line: line, content: ""))
                index += name.count
                continue
            }
            found.append(PresentedContent(line: line, content: String(text[(brace + 1)..<end])))
            index = brace + 1
        }
        return found
    }

    /// The index of the bracket that closes the one at `start`.
    private static func closing(_ text: [Character], from start: Int, open: Character, close: Character) -> Int? {
        var depth = 0
        for index in start..<text.count {
            if text[index] == open { depth += 1 }
            if text[index] == close {
                depth -= 1
                if depth == 0 { return index }
            }
        }
        return nil
    }
}
