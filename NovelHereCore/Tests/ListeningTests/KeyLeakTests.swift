import AzureTTS
import Foundation
import ListeningContracts
import Storage
import Testing
import TTSConfig
import TTSControl
@testable import Listening

/// design-2 §7.3: a key typed in the setup reaches only the Keychain (on Add), the
/// `TransientSecretStore` (for the length of one call) and the header of the requests made
/// with it. The setup path is run end to end on the scripted network (fetch, sample, Add,
/// an edit, Refresh, a failed 401 fetch), then the key's text, its base64 and its
/// percent-encoded forms are looked for everywhere else: every file under Application
/// Support (the database and its journal, the voice-list cache), the diagnostics export,
/// the stored config's JSON, UserDefaults, and the descriptions of every value and error
/// that carried it.
@MainActor @Suite(.serialized) struct KeyLeakTests {
    /// A made-up key whose text appears nowhere else.
    static let key = "NHLeak" + UUID().uuidString.replacingOccurrences(of: "-", with: "")

    static var forms: [String] {
        [
            key,
            Data(key.utf8).base64EncodedString(),
            key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key,
            String(key.reversed()),
        ]
    }

    static func leaks(in data: Data) -> [String] {
        forms.filter { data.range(of: Data($0.utf8)) != nil }
    }

    static func leaks(in text: String) -> [String] {
        forms.filter { text.contains($0) }
    }

    @Test func theKeyIsOnlyInTheKeychainTheTransientStoreAndTheHeader() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        let services = rig.services!
        let region = AzureRegionChoice.listed(try #require(AzureRegion.region(id: "eastasia")))
        var descriptions: [String] = []

        // Page 1, page 2's sample, page 3's Add.
        rig.spaceOneOffCall()
        let catalog = try await services.fetchAzureVoices(region: region, key: Self.key)
        #expect(services.transientSecrets.transientCount == 0)
        let voice = try #require(catalog.defaultVoice(appLocale: "zh-CN"))
        let config = AzureVoiceConfig(host: region.host, region: region.id, voice: voice.shortName)
        let request = SampleRequest(config: config, text: "你好，我会用这个声音为你朗读。", key: .unsaved(Self.key))
        descriptions += [String(describing: request), String(reflecting: request), "\(request.key)"]
        rig.spaceOneOffCall()
        _ = try await services.playSample(request)
        #expect(services.transientSecrets.transientCount == 0)
        let setup = AzureVoiceSetup(name: "Microsoft Azure 晓晓 多语言", key: Self.key, config: config)
        descriptions += [String(describing: setup), String(reflecting: setup), "\(setup)"]
        let id = try await services.addAzureVoice(setup)

        // The editor and Refresh, with the saved key.
        try await services.updateAzureVoice(id: id, .pitch(percent: 10))
        rig.spaceOneOffCall()
        _ = try await services.refreshAzureVoices(configID: id)
        rig.spaceOneOffCall()
        _ = try await services.playSample(SampleRequest(config: config, text: "你好。", key: .config(id: id)))
        #expect(services.transientSecrets.transientCount == 0)

        // A failed fetch: the error carries no key.
        rig.oneOff.answerVoiceList(OneOffListAnswer(response: OneOffResponse(outcome: .httpStatus(401), status: 401)))
        do throws(CloudCallFailure) {
            rig.spaceOneOffCall()
            _ = try await services.fetchAzureVoices(region: region, key: Self.key)
            Issue.record("a 401 fetch succeeded")
        } catch {
            #expect(error == .keyRejected(regionID: "eastasia"))
            descriptions += [String(describing: error), String(reflecting: error)]
        }
        #expect(services.transientSecrets.transientCount == 0)
        await rig.settle()
        services.database.diagnostics.flush()

        // Where it must be: the Keychain item of the saved voice, and the requests' header.
        #expect(rig.secrets.secrets(for: SecretReference(configID: id))?.primary == Self.key)
        #expect(rig.oneOff.sentKeys.allSatisfy { $0 == Self.key })
        #expect(rig.oneOff.sentKeys.count == 5)
        // No other Keychain item holds it.
        for reference in rig.secrets.references() where reference.configID != id {
            #expect(rig.secrets.secrets(for: reference)?.primary != Self.key)
        }

        // Where it must not be.
        for description in descriptions {
            #expect(Self.leaks(in: description).isEmpty, "\(description)")
        }
        let export = try await services.exportDiagnostics()
        #expect(Self.leaks(in: export).isEmpty, "diagnostics export")
        for row in try await services.database.cloudConfigs.all() {
            #expect(Self.leaks(in: row.storedJSON.serialized()).isEmpty, "config row \(row.id)")
            #expect(Self.leaks(in: row.name).isEmpty)
        }
        let files = FileManager.default.enumerator(at: rig.directory, includingPropertiesForKeys: nil)?.allObjects ?? []
        var read = 0
        for case let file as URL in files {
            guard let data = try? Data(contentsOf: file) else { continue }
            read += 1
            #expect(Self.leaks(in: data).isEmpty, "\(file.lastPathComponent)")
        }
        #expect(read >= 2, "the database and the voice-list cache")
        let cache = ApplicationSupportLayout(rig.directory).voiceList(host: region.host!)
        #expect(FileManager.default.fileExists(atPath: cache.path))
        let defaults = UserDefaults.standard.dictionaryRepresentation().map { "\($0.key)=\($0.value)" }.joined(separator: "\n")
        #expect(Self.leaks(in: defaults).isEmpty, "UserDefaults")
    }
}
