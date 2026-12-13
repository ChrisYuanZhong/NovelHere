#if DEBUG
    import AzureTTS
    import Foundation
    import Listening
    import OSLog
    import TTSConfig

    /// The setup's and the editor's harnesses (design-2 §7.4, §16 items 7 and 8). Debug
    /// builds only. Logged under the category DebugVoices: counts, ids and the mapped
    /// failure, never a key.
    ///
    /// - `-NHVoiceListStub ok|401|offline|429|dns|nonjson`: every one-off call (the voice
    ///   list and Refresh, Play Sample, the "no such region" check) is answered by the stub
    ///   after the consent check, and nothing reaches the network. `ok` serves the saved
    ///   voice list of `Spikes/azure-measure/out/C-voices-full.json` (public data, no key;
    ///   the test fixture `voices-sample.json` when that file is missing), and Play Sample
    ///   is spoken by the on-device voice. A voice the setup adds under the stub is saved
    ///   turned off, so its made-up key is never used for playback; `-NHAddAzureVoice`'s
    ///   voices, whose key is real, are not.
    /// - `-NHVerifyVoices 1`: fetches the voice list once through the setup's path: with
    ///   the first Azure config's saved key when there is one (`refreshAzureVoices`, run C),
    ///   else, only under the stub, with a made-up key for East Asia. Logs the voice count,
    ///   the config's key ID, the requests the one-off client sent and the guard's remainder.
    enum DebugVoices {
        nonisolated static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "DebugVoices")

        /// The repository this build was compiled from: <repository>/NovelHere/<this file>.
        private static let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()

        static func stub(_ argument: String) -> OneOffStub? {
            switch argument.lowercased() {
            case "ok": .ok(voices: savedVoiceList())
            case "401": .unauthorized
            case "offline": .offline
            case "429": .busy
            case "dns": .dns
            case "nonjson": .nonJSON
            default: nil
            }
        }

        /// The saved public voice list (912 voices), or the 68-voice test fixture.
        static func savedVoiceList() -> [AzureVoiceInfo] {
            let candidates = [
                repository.appendingPathComponent("Spikes/azure-measure/out/C-voices-full.json"),
                repository.appendingPathComponent("NovelHereCore/Tests/TTSConfigTests/Fixtures/voices-sample.json"),
            ]
            for file in candidates {
                guard let data = try? Data(contentsOf: file), let voices = try? AzureVoiceInfo.decodeList(data),
                      !voices.isEmpty else { continue }
                logger.info("Stub voice list: \(voices.count, privacy: .public) voices from \(file.lastPathComponent, privacy: .public)")
                return voices
            }
            logger.error("Stub voice list: no saved list could be read; serving none")
            return []
        }
    }

    extension AppModel {
        /// `-NHVoiceListStub`, at once after the launch (before the automation's consent).
        func installDebugVoiceStub(_ services: NovelHereServices) {
            guard let raw = defaults.string(forKey: "NHVoiceListStub") else { return }
            guard let stub = DebugVoices.stub(raw) else {
                DebugVoices.logger.error("-NHVoiceListStub wants ok, 401, offline, 429, dns or nonjson; ignored")
                return
            }
            services.installOneOffStub(stub)
            DebugVoices.logger.info("One-off stub installed: \(raw, privacy: .public)")
        }

        /// `-NHVerifyVoices 1`, after the automation's consent and `-NHAddAzureVoice`.
        func verifyVoicesIfAsked(_ services: NovelHereServices) async {
            guard defaults.bool(forKey: "NHVerifyVoices") else { return }
            let config = await configsForVerify(services).first
            do throws(CloudCallFailure) {
                let catalog: AzureVoiceCatalog
                if let config {
                    DebugVoices.logger.info(
                        "VerifyVoices: config key ID \(config.keyID ?? "none", privacy: .public), host \(config.host ?? "", privacy: .public)")
                    catalog = try await services.refreshAzureVoices(configID: config.id)
                } else if defaults.string(forKey: "NHVoiceListStub") != nil {
                    let region = AzureRegionChoice.listed(AzureRegion.region(id: "eastasia")!)
                    catalog = try await services.fetchAzureVoices(region: region, key: "0000000000000000stub0000000000000000")
                } else {
                    DebugVoices.logger.error("VerifyVoices: no Azure config and no stub; nothing sent")
                    return
                }
                DebugVoices.logger.info(
                    "VerifyVoices: \(catalog.voices.count, privacy: .public) voices for \(catalog.host, privacy: .public); default \(catalog.defaultVoice(appLocale: AzureSetupText.voiceLocale)?.shortName ?? "none", privacy: .public); one-off requests sent \(services.oneOffRequestsSent, privacy: .public)")
            } catch {
                DebugVoices.logger.error(
                    "VerifyVoices failed: \(String(describing: error), privacy: .public); one-off requests sent \(services.oneOffRequestsSent, privacy: .public)")
            }
            #if targetEnvironment(simulator)
                DebugListening.logRemainder()
            #endif
        }

        /// The Azure configs with a key, as stored now (the model's mirror may not have
        /// caught up with the voices the automation added yet).
        private func configsForVerify(_ services: NovelHereServices) async -> [ConfigSummary] {
            var stored = services.configs().makeAsyncIterator()
            return (await stored.next() ?? []).filter { $0.azure != nil && $0.hasKey }
        }
    }
#endif
