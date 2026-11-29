import Foundation
import Testing
@testable import TTSConfig

enum Fixture {
    /// The fake key inside azure-sample.json.
    static let fakeKey = "REDACTED_TEST_KEY_0000000000000000"

    static func data(_ name: String) throws -> Data {
        let directory = try #require(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        return try Data(contentsOf: directory.appendingPathComponent(name))
    }

    static func sampleData() throws -> Data { try data("azure-sample.json") }

    static func sample() throws -> JSONValue { try JSONValue.parse(sampleData()) }

    /// The sample with some paths replaced (nil removes the key).
    static func sample(_ changes: ([JSONPathKey], JSONValue?)...) throws -> JSONValue {
        var json = try sample()
        for (path, value) in changes { json.set(value, at: path) }
        return json
    }

    /// The sample with another SSML body template.
    static func sample(template: String) throws -> JSONValue {
        try sample((Path.template, .string(template)))
    }
}

enum Path {
    static let step: [JSONPathKey] = ["ttsHandles", 0]
    static let url: [JSONPathKey] = step + ["url"]
    static let script: [JSONPathKey] = step + ["params", "text", 0]
    static let template: [JSONPathKey] = step + ["params", "text", 1]
    static let stepHeaders: [JSONPathKey] = step + ["httpConfigs", "headers"]
    static let keyHeader: [JSONPathKey] = stepHeaders + ["ocp-apim-subscription-key"]
}

/// Goes through the public entry point, so the JSON text path is exercised too.
func importOne(_ json: JSONValue) throws -> ImportedCloudConfig {
    let configs = try TTSConfigImporter.importConfigs(from: json.serialized())
    try #require(configs.count == 1)
    return configs[0]
}

func speak(_ inner: String, attributes: String = "xml:lang=\"zh-CN\"") -> String {
    "<speak version=\"1.0\" xmlns=\"http://www.w3.org/2001/10/synthesis\" "
        + "xmlns:mstts=\"https://www.w3.org/2001/mstts\" \(attributes)>\(inner)</speak>"
}

func plainConfig(voice: String = "zh-CN-XiaoxiaoNeural") -> AzureVoiceConfig {
    AzureVoiceConfig(region: "westus", voice: voice, language: "zh-CN")
}

func styledConfig() -> AzureVoiceConfig {
    AzureVoiceConfig(
        region: "eastasia", voice: "zh-CN-XiaoxiaoNeural", language: "zh-CN",
        style: "cheerful", styleDegree: "2", role: "Girl", pitch: "+5%", serverRate: "+10%")
}
