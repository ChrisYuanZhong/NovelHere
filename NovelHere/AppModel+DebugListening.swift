#if DEBUG && targetEnvironment(simulator)
    import AzureTTS
    import Foundation
    import Listening
    import ListeningContracts
    import ListeningCoordinator
    import ListeningScheduler
    import OSLog
    import Playback

    /// The listening harnesses of the simulator's test runs (design-2 §2.5, plan §6.3): the
    /// DEBUG spend guard of the live Azure runs, the request-size and ahead-target caps, and
    /// the speed and on-device-voice probes. Debug builds in the simulator only: none of it
    /// exists on a device or in a Release build. Numbers only are logged (subsystem
    /// com.chriszhong.NovelHere, category DebugListening): never a key, never book text.
    ///
    /// Arguments read before the launch (`prepareBeforeLaunch`):
    /// - `-NHAzureBudgetReset 1`: removes the stored remainder (the guard is off).
    /// - `-NHAzureBudget requests:characters`: arms the guard, only when no remainder is
    ///   stored; otherwise the argument is ignored and the log says what is left.
    /// - `-NHRequestSizeOverride n`: every config's later requests are at most n characters
    ///   (`SchedulerConfig.requestSizeOverride`; 150 on live runs, 300 on download runs).
    /// - `-NHAheadTargetOverride s`: the ahead buffer is s seconds of listening
    ///   (`SchedulerConfig.aheadTargetOverride`; 30 on live runs).
    /// - `-NHLoseAudioOutput s[:stays]`: s seconds after a play, the renderer's output unit is
    ///   stopped behind the engine's back, as the simulator lost its output when the Mac's
    ///   output device changed (`EngineAudioRenderer.DebugOutputLoss`; with `stays`, every
    ///   graph that plays after it loses its output at once). Log category Playback.
    ///
    /// After the launch automation's play (`runDebugListening`), in this order:
    /// - `-NHFakeActiveVoice fixed`: every snapshot reports a Fixed Speed voice
    ///   (`SpeedSupport.fixed`), for the speed control's Fixed Speed state with no Azure.
    /// - `-NHMeasureLocalRates 1`: renders `LocalSpeechRate.measurementSentence` with the
    ///   best zh-CN on-device voice at utterance rates 0.30 … 1.00 and logs one line per
    ///   rate (seconds and the multiplier against the default rate 0.5), for
    ///   `LocalSpeechRate.table` (design-2 §1.9). No request.
    /// - `-NHSetRateAfter seconds:rate`: the speed released that many seconds after
    ///   playback started (run B).
    enum DebugListening {
        nonisolated static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "DebugListening")
        /// Once per process, not again on a retried launch.
        private static var isPrepared = false

        /// The guard is installed for the process before `NovelHereServices` launches, so the
        /// first keyed request of the launch already asks it (`RequestFactory`).
        static func prepareBeforeLaunch(_ defaults: UserDefaults) {
            guard !isPrepared else { return }
            isPrepared = true
            let spendGuard = AzureSpendGuard(store: UserDefaultsSpendGuardStore()) { event in log(event) }
            AzureSpendGuard.install(spendGuard)
            if defaults.bool(forKey: AzureSpendGuard.resetArgumentKey) {
                spendGuard.reset()
            }
            if let text = defaults.string(forKey: AzureSpendGuard.budgetArgumentKey) {
                if let budget = AzureSpendGuard.Budget(argument: text) {
                    spendGuard.armIfUnarmed(budget)
                } else {
                    logger.error("Spend guard: -NHAzureBudget wants requests:characters; ignored")
                }
            }
            logRemainder(spendGuard)
            if let raw = defaults.string(forKey: "NHRequestSizeOverride") {
                if let size = Int(raw), size > 0 {
                    SchedulerConfig.requestSizeOverride = size
                    logger.info("Request size override: \(SchedulerConfig.requestSizeOverride ?? 0, privacy: .public)")
                } else {
                    logger.error("-NHRequestSizeOverride wants a number of characters; ignored")
                }
            }
            if let raw = defaults.string(forKey: "NHLoseAudioOutput") {
                if let loss = EngineAudioRenderer.DebugOutputLoss(argument: raw) {
                    EngineAudioRenderer.debugOutputLoss = loss
                    logger.info(
                        "Lost output harness: after \(loss.afterSeconds, privacy: .public) s, stays lost \(loss.staysLost, privacy: .public)")
                } else {
                    logger.error("-NHLoseAudioOutput wants seconds or seconds:stays; ignored")
                }
            }
            if let raw = defaults.string(forKey: "NHAheadTargetOverride") {
                if let seconds = Double(raw), seconds >= 0 {
                    SchedulerConfig.aheadTargetOverride = seconds
                    logger.info("Ahead target override: \(seconds, privacy: .public) s")
                } else {
                    logger.error("-NHAheadTargetOverride wants seconds; ignored")
                }
            }
        }

        static func logRemainder(_ spendGuard: AzureSpendGuard? = AzureSpendGuard.installed) {
            if let remainder = spendGuard?.remainder {
                logger.info(
                    "Spend guard remainder: \(remainder.requests, privacy: .public) requests, \(remainder.characters, privacy: .public) characters; keyless checks \(spendGuard?.keylessChecks ?? 0, privacy: .public), refusals \(spendGuard?.refusals ?? 0, privacy: .public)")
            } else {
                logger.info("Spend guard: off (nothing stored)")
            }
        }

        /// Called by the guard on whatever thread asked it.
        nonisolated private static func log(_ event: AzureSpendGuard.Event) {
            switch event {
            case .armed(let budget):
                logger.info("Spend guard armed: \(budget.requests, privacy: .public):\(budget.characters, privacy: .public)")
            case .argumentIgnored(let remaining):
                logger.info(
                    "Spend guard argument ignored; remaining \(remaining.requests, privacy: .public):\(remaining.characters, privacy: .public)")
            case .reset:
                logger.info("Spend guard reset")
            case .admitted(let characters, let remaining):
                logger.info(
                    "Spend guard admitted \(characters, privacy: .public) characters; remaining \(remaining.requests, privacy: .public):\(remaining.characters, privacy: .public)")
            case .refused(let characters, let remaining):
                logger.error(
                    "Spend guard refused \(characters, privacy: .public) characters; remaining \(remaining.requests, privacy: .public):\(remaining.characters, privacy: .public)")
            case .returned(let characters, let remaining):
                logger.info(
                    "Spend guard returned \(characters, privacy: .public) characters; remaining \(remaining.requests, privacy: .public):\(remaining.characters, privacy: .public)")
            case .keylessCheck(let count):
                logger.info("Spend guard keyless check \(count, privacy: .public)")
            }
        }

        /// `-NHSetRateAfter seconds:rate` (run B): the speed released `seconds` after
        /// playback started, through the command path a lock-screen rate change takes.
        struct RateChange: Equatable {
            var afterSeconds: Double
            var rate: Double

            init?(argument: String) {
                let parts = argument.split(separator: ":")
                guard parts.count == 2, let seconds = Double(parts[0]), let rate = Double(parts[1]),
                      seconds >= 0, rate > 0 else { return nil }
                afterSeconds = seconds
                self.rate = rate
            }
        }
    }

    extension AppModel {
        /// The harnesses that need the launched facade (see `DebugListening`).
        func runDebugListening(_ services: NovelHereServices) async {
            if let raw = defaults.string(forKey: "NHFakeActiveVoice") {
                if raw.lowercased() == "fixed" {
                    await services.overrideSpeedSupport(.fixed)
                    DebugListening.logger.info("FakeActiveVoice: speed support is fixed")
                } else {
                    DebugListening.logger.error("-NHFakeActiveVoice wants fixed; ignored")
                }
            }
            if defaults.bool(forKey: "NHMeasureLocalRates") {
                await measureLocalRates(services)
            }
            if let raw = defaults.string(forKey: "NHSetRateAfter") {
                guard let change = DebugListening.RateChange(argument: raw) else {
                    DebugListening.logger.error("-NHSetRateAfter wants seconds:rate; ignored")
                    return
                }
                await setRate(after: change, services: services)
            }
        }

        /// One line per utterance rate, then the table's points as Swift for
        /// `LocalSpeechRate.table`.
        private func measureLocalRates(_ services: NovelHereServices) async {
            let voices = await services.onDeviceVoices().flatMap(\.voices)
            guard let voice = LocalVoiceSelection.candidates(installed: voices, preferredID: nil, language: "zh-CN").first
            else {
                DebugListening.logger.error("MeasureLocalRates: no zh-CN voice installed")
                return
            }
            DebugListening.logger.info(
                "MeasureLocalRates: voice \(voice.id, privacy: .public), \(LocalSpeechRate.measurementSentence.count, privacy: .public) characters")
            do {
                let measured = try await LocalSpeechRate.measure(voiceID: voice.id)
                for row in measured {
                    DebugListening.logger.info(
                        "MeasureLocalRates: rate \(row.rate, format: .fixed(precision: 2), privacy: .public) total \(row.totalSeconds, format: .fixed(precision: 3), privacy: .public) s speech \(row.speechSeconds, format: .fixed(precision: 3), privacy: .public) s multiplier \(row.multiplier ?? 0, format: .fixed(precision: 3), privacy: .public)")
                }
                DebugListening.logger.info("MeasureLocalRates: done, \(measured.count, privacy: .public) rates")
            } catch {
                DebugListening.logger.error("MeasureLocalRates failed: \(String(describing: error), privacy: .public)")
            }
        }

        /// Waits for playback to start (cloud audio or the on-device voice), then
        /// `afterSeconds` more, then sets the speed.
        private func setRate(after change: DebugListening.RateChange, services: NovelHereServices) async {
            func isSpeaking() -> Bool {
                let state = services.coordinator.snapshot.state
                return state == .playing || state == .onDeviceVoice
            }
            var waits = 0
            while !isSpeaking(), waits < 600 {
                waits += 1
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard isSpeaking() else {
                DebugListening.logger.error("SetRateAfter: playback never started; no speed set")
                return
            }
            try? await Task.sleep(for: .seconds(change.afterSeconds))
            let sentence = services.coordinator.snapshot.sentence
            DebugListening.logger.info(
                "SetRateAfter: speed \(change.rate, privacy: .public) at chapter \(sentence?.chapterIndex ?? -1, privacy: .public), sentence \(sentence?.sentenceIndex ?? -1, privacy: .public)")
            await services.coordinator.setRate(change.rate)
        }
    }
#endif
