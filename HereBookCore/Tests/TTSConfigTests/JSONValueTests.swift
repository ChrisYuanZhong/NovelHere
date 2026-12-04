import Foundation
import Testing
@testable import TTSConfig

@Suite struct JSONValueTests {
    @Test func parsesEveryKind() throws {
        let json = try JSONValue.parse(Data(#"{"n":null,"t":true,"f":false,"i":1,"d":0.5,"s":"x","a":[1,"2"],"o":{}}"#.utf8))
        guard case .null? = json["n"], case .bool(true)? = json["t"], case .bool(false)? = json["f"],
              case .int(1)? = json["i"], case .double(0.5)? = json["d"], case .string("x")? = json["s"],
              case .array? = json["a"], case .object? = json["o"] else {
            Issue.record("unexpected kinds: \(json)")
            return
        }
        #expect(json["a"] == [1, "2"])
    }

    @Test func booleansAndNumbersStayApart() throws {
        #expect(try JSONValue.parse(Data("1".utf8)) != .bool(true))
        #expect(try JSONValue.parse(Data("true".utf8)) != .int(1))
        #expect(try JSONValue.parse(Data("\"1\"".utf8)) != .int(1))
    }

    @Test func integersAndFractionsCompareByValue() {
        #expect(JSONValue.int(1) == .double(1.0))
        #expect(JSONValue.double(700) == .int(700))
        #expect(JSONValue.int(1) != .double(1.5))
        #expect(JSONValue.double(0.6600000262260437) == 0.6600000262260437)
    }

    @Test func largeIntegersAndDoublesSurvive() throws {
        let text = #"{"big":9007199254740993,"neg":-9223372036854775808,"rate":0.6600000262260437,"exp":1e-7}"#
        let json = try JSONValue.parse(Data(text.utf8))
        #expect(json["big"] == .int(9_007_199_254_740_993))
        let again = try JSONValue.parse(json.serialized())
        #expect(again == json)
        #expect(String(decoding: json.serialized(), as: UTF8.self).contains("9007199254740993"))
        #expect(String(decoding: json.serialized(), as: UTF8.self).contains("0.6600000262260437"))
    }

    @Test func serializationIsDeterministicAndEscaped() throws {
        let json: JSONValue = ["b": "line\nbreak \"q\" \\ \u{1}\t/ 晓晓 ☁️", "a": [nil, true, 1.5, []], "c": [:]]
        let text = String(decoding: json.serialized(), as: UTF8.self)
        #expect(text == #"{"a":[null,true,1.5,[]],"b":"line\nbreak \"q\" \\ \u0001\t/ 晓晓 ☁️","c":{}}"#)
        #expect(try JSONValue.parse(json.serialized()) == json)
        #expect(try JSONValue.parse(json.serialized(pretty: true)) == json)
        #expect(JSONValue.double(.nan).serialized() == Data("null".utf8))
    }

    /// A file a person saved (the DEBUG fixture loader reads one): a byte order mark,
    /// trailing commas, UTF-16.
    @Test func parsesWhatHandEditedFilesHave() throws {
        let sample = try Fixture.sample()
        var withBOM = Data([0xEF, 0xBB, 0xBF])
        withBOM.append(try Fixture.sampleData())
        #expect(try JSONValue.parse(withBOM) == sample)

        let text = String(decoding: try Fixture.sampleData(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(try JSONValue.parse(Data(("[" + text + ",]").utf8)) == [sample])

        let utf16 = try #require(text.data(using: .utf16))
        #expect(try JSONValue.parse(utf16) == sample)
    }

    @Test func codableRoundTrip() throws {
        let json = try Fixture.sample()
        let data = try JSONEncoder().encode(json)
        #expect(try JSONDecoder().decode(JSONValue.self, from: data) == json)
    }

    @Test func looseAccessors() {
        #expect(JSONValue.string(" 12 ").looseInt == 12)
        #expect(JSONValue.double(12.9).looseInt == 12)
        #expect(JSONValue.string("").looseInt == nil)
        #expect(JSONValue.string("abc").looseDouble == nil)
        #expect(JSONValue.int(7).looseString == "7")
        #expect(JSONValue.double(7).looseString == "7")
        #expect(JSONValue.double(0.5).looseString == "0.5")
        #expect(JSONValue.null.looseString == nil)
        #expect(JSONValue.string("1").looseBool && JSONValue.int(1).looseBool && JSONValue.bool(true).looseBool)
        #expect(!JSONValue.string("0").looseBool && !JSONValue.string("").looseBool && !JSONValue.null.looseBool)
        #expect(JSONValue.string("nan").looseDouble == nil)
    }

    @Test func pathEditing() {
        var json: JSONValue = ["a": ["b": [1, 2]]]
        json.set(9, at: ["a", "b", 1])
        json.set("new", at: ["x", "y"])
        json.set(nil, at: ["a", "missing"])
        json.set(5, at: ["a", "b", 7])
        #expect(json == ["a": ["b": [1, 9]], "x": ["y": "new"]])
        json.set(nil, at: ["x"])
        #expect(json == ["a": ["b": [1, 9]]])
        #expect(json[path: ["a", "b", 0]] == 1)
        #expect(json[path: ["a", "b", 5]] == nil)
        #expect(json[path: ["a", 0]] == nil)
    }
}
