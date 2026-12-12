import Foundation
import Testing
import CoreModel

@Suite struct VoiceFingerprintTests {
    private let xiaoxiao = VoiceFingerprint(
        serviceFamily: "azure",
        voice: "zh-CN-XiaoxiaoNeural",
        style: "chat",
        pitch: "+0Hz",
        outputFormat: "audio-24khz-48kbitrate-mono-mp3"
    )

    @Test func stableFormsArePinned() {
        // Stored audio is keyed by these values: they must never change.
        #expect(xiaoxiao.stableString == "family=azure;voice=zh-CN-XiaoxiaoNeural;style=chat;pitch=+0Hz;format=audio-24khz-48kbitrate-mono-mp3")
        #expect(xiaoxiao.stableHash == "bab43e5564cdeb33d7c017204496d92a")
        #expect(xiaoxiao.description == xiaoxiao.stableString)
        #expect(StableHash.sha256Hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(StableHash.sha256Hex(Data("abc".utf8)) == StableHash.sha256Hex("abc"))
    }

    @Test func absentFieldsAreOmittedAndEmptyCountsAsAbsent() {
        let plain = VoiceFingerprint(serviceFamily: "azure", voice: "v", outputFormat: "f")
        #expect(plain.stableString == "family=azure;voice=v;format=f")
        let blank = VoiceFingerprint(serviceFamily: " azure ", voice: "v\n", style: "", pitch: "  ", outputFormat: "f", serverRate: "")
        #expect(blank == plain)
        #expect(blank.hashValue == plain.hashValue)
        #expect(blank.style == nil && blank.pitch == nil && blank.serverRate == nil)
        #expect(blank.stableHash == plain.stableHash)
    }

    @Test func everyFieldChangesTheFingerprint() {
        let base = VoiceFingerprint(serviceFamily: "azure", voice: "v", style: "s", pitch: "p", outputFormat: "f", serverRate: "r")
        let variants = [
            VoiceFingerprint(serviceFamily: "system", voice: "v", style: "s", pitch: "p", outputFormat: "f", serverRate: "r"),
            VoiceFingerprint(serviceFamily: "azure", voice: "w", style: "s", pitch: "p", outputFormat: "f", serverRate: "r"),
            VoiceFingerprint(serviceFamily: "azure", voice: "v", style: "t", pitch: "p", outputFormat: "f", serverRate: "r"),
            VoiceFingerprint(serviceFamily: "azure", voice: "v", style: "s", pitch: "q", outputFormat: "f", serverRate: "r"),
            VoiceFingerprint(serviceFamily: "azure", voice: "v", style: "s", pitch: "p", outputFormat: "g", serverRate: "r"),
            VoiceFingerprint(serviceFamily: "azure", voice: "v", style: "s", pitch: "p", outputFormat: "f", serverRate: "x"),
            VoiceFingerprint(serviceFamily: "azure", voice: "v", style: "s", pitch: "p", outputFormat: "f"),
        ]
        let hashes = Set(variants.map(\.stableHash) + [base.stableHash])
        #expect(hashes.count == variants.count + 1)
        #expect(Set(variants + [base]).count == variants.count + 1)
    }

    @Test func separatorsInValuesCannotForgeAnotherFingerprint() {
        let forged = VoiceFingerprint(serviceFamily: "azure", voice: "v;style=s", outputFormat: "f")
        let real = VoiceFingerprint(serviceFamily: "azure", voice: "v", style: "s", outputFormat: "f")
        #expect(forged.stableString == "family=azure;voice=v%3Bstyle%3Ds;format=f")
        #expect(forged.stableString != real.stableString)
        #expect(VoiceFingerprint(serviceFamily: "system", voice: "语舒 100%", outputFormat: "pcm").stableString
                == "family=system;voice=%E8%AF%AD%E8%88%92%20100%25;format=pcm")
    }

    @Test func codableRoundTripsAndNormalizesOnDecode() throws {
        let data = try JSONEncoder().encode(xiaoxiao)
        #expect(try JSONDecoder().decode(VoiceFingerprint.self, from: data) == xiaoxiao)

        let json = #"{"serviceFamily":"azure","voice":" v ","style":"","outputFormat":"f"}"#
        let decoded = try JSONDecoder().decode(VoiceFingerprint.self, from: Data(json.utf8))
        #expect(decoded == VoiceFingerprint(serviceFamily: "azure", voice: "v", outputFormat: "f"))
    }

    /// design-2 §1.3, §1.8: the speed is the `rate` field; one voice's audio at every speed
    /// is that voice's audio.
    @Test func theRateIsPinnedAndIgnoredForTheVoice() {
        let fast = VoiceFingerprint(
            serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", style: "chat", pitch: "+0Hz",
            outputFormat: "audio-24khz-48kbitrate-mono-mp3", serverRate: "1.35")
        #expect(fast.stableString == xiaoxiao.stableString + ";rate=1.35")
        #expect(fast.ignoringRate == xiaoxiao)
        #expect(fast.ignoringRate.stableString == xiaoxiao.stableString)
        #expect(xiaoxiao.ignoringRate == xiaoxiao)
        #expect(fast.isSameVoice(as: xiaoxiao))
        #expect(xiaoxiao.isSameVoice(as: fast))
        #expect(fast != xiaoxiao)
        let otherPitch = VoiceFingerprint(
            serviceFamily: "azure", voice: "zh-CN-XiaoxiaoNeural", style: "chat", pitch: "+5%",
            outputFormat: "audio-24khz-48kbitrate-mono-mp3", serverRate: "1.35")
        #expect(!otherPitch.isSameVoice(as: fast))
        // The pinned strings are unchanged.
        #expect(xiaoxiao.stableHash == "bab43e5564cdeb33d7c017204496d92a")
    }
}

