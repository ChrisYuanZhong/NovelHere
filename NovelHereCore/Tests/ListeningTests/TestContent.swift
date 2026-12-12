import Foundation

/// What the tests store and import: the config with a placeholder key
/// (`ServicesRig.importConfig`), and a TXT book made of Lu Xun's
/// 故乡 (1921, public domain; `Fixtures/luxun-guxiang.txt`).
enum TestContent {
    static let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
    /// The repository root: <repository>/NovelHereCore/Tests/ListeningTests/<this file>.
    static let repository = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let configFile = fixtures.appendingPathComponent("azure-config.json")
    static let configID = "nh-test-azure-xiaoxiao"
    /// The voice of the config file.
    static let configVoice = "zh-CN-XiaoxiaoNeural"
    /// The key the config file carries (a placeholder, not a key of any service).
    static let placeholderKey = "placeholder-test-key-for-novelhere-tests"

    /// The story's paragraphs; the one at index 1 is what the fixture audio says.
    static let paragraphs = try! String(contentsOf: fixtures.appendingPathComponent("luxun-guxiang.txt"), encoding: .utf8)
        .split(separator: "\n").map(String.init).filter { !$0.isEmpty }

    /// Six chapters with TXT headings (the story twice, about nine minutes of audio).
    /// Chapter 1 begins with the paragraph the fixture audio speaks.
    static let book = (1...2).flatMap { round in
        [
            "第\(round == 1 ? "一" : "四")章", paragraphs[1], paragraphs[2], paragraphs[3], paragraphs[4], paragraphs[5],
            paragraphs[6],
            "第\(round == 1 ? "二" : "五")章", paragraphs[7], paragraphs[8], paragraphs[9], paragraphs[10],
            "第\(round == 1 ? "三" : "六")章", paragraphs[11], paragraphs[12], paragraphs[13], paragraphs[14],
        ]
    }.joined(separator: "\n")
}
