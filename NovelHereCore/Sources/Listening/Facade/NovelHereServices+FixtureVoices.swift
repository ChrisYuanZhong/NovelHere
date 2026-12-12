#if DEBUG
    import Foundation
    import Storage
    import TTSConfig

    // DEBUG builds and tests only (decision 87): the voices of the local fixture file, added
    // with Add Voice. A fixture loader for the simulator, not an import: no preview, no
    // screen, and nothing of the file is logged here or returned.

    extension NovelHereServices {
        /// What `addFixtureVoices` did: counts, and the failures' kinds.
        public struct FixtureVoicesResult: Sendable, Equatable {
            public var added = 0
            /// Voices skipped because a stored config has their key, host and voice.
            public var alreadyListed = 0
            public var failures: [ConfigSaveFailure] = []
        }

        /// `-NHAddAzureVoice`: each voice of a `LocalAzureFixture` file (`data`) added with
        /// `addAzureVoice`, its later request size the file's `maxWordCount`, turned on also
        /// under `-NHVoiceListStub` (the file's key is real; only the setup's made-up key is
        /// saved turned off). A voice whose key fingerprint, host and voice a stored config
        /// has already (one added before, or one an earlier build imported) is skipped: the
        /// simulator is launched with the argument again and again, and a relaunch adds
        /// nothing.
        public func addFixtureVoices(_ data: Data) async -> FixtureVoicesResult {
            var result = FixtureVoicesResult()
            let stored: [StoredCloudConfig]
            do throws(StorageError) {
                stored = try await database.cloudConfigs.all()
            } catch {
                result.failures.append(.storage(error))
                return result
            }
            var listed = Set(stored.compactMap { row in
                StoredConfigShape(row).azure.map { FixtureVoiceIdentity(keyFingerprint: row.keyFingerprint, config: $0) }
            })
            for voice in LocalAzureFixture.voices(in: data) {
                let identity = FixtureVoiceIdentity(
                    keyFingerprint: ConfigSecrets(primary: voice.key).keyFingerprint, config: voice.config)
                guard !listed.contains(identity) else {
                    result.alreadyListed += 1
                    continue
                }
                do throws(ConfigSaveFailure) {
                    _ = try await addAzureVoice(
                        AzureVoiceSetup(
                            name: voice.name, key: voice.key, config: voice.config,
                            laterRequestSize: voice.config.maxRequestCharacters),
                        id: UUID().uuidString)
                    listed.insert(identity)
                    result.added += 1
                } catch {
                    result.failures.append(error)
                }
            }
            return result
        }
    }

    /// What makes two voices the same one for `addFixtureVoices`.
    private struct FixtureVoiceIdentity: Hashable {
        var keyFingerprint: String?
        var host: String
        var voice: String

        init(keyFingerprint: String?, config: AzureVoiceConfig) {
            self.keyFingerprint = keyFingerprint
            host = config.host
            voice = config.voice
        }
    }
#endif
