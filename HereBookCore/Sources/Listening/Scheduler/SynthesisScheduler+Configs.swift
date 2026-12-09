import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSControl
import TTSPlanning

// The configs: who the gate knows, which one playback buys from (PLAN 5.4), and what the
// UI is told about them (`LinkStatus`).
extension SynthesisScheduler {
    var now: TimeInterval { dependencies.clock.now() }

    /// Registers the usable configs with the gate, removes those that are gone or no longer
    /// usable, and sets the user's order. An edit of the key or the host starts the
    /// config's own state over (`credentialsChanged`) and releases a hold for its secrets.
    /// An edit of anything else the server judges a request by (the model, the voice, the
    /// format, the URL's path: `CloudVoiceConfig.requestSettings`) ends a "Voice settings
    /// error" and starts the run of piece errors over (`settingsChanged`).
    func apply(_ configs: [SchedulerConfig]) {
        let previous = roster
        roster = ConfigRoster(configs, synthesisRate: previous.synthesisRate, speeds: previous.speeds)
        // The Short-term Buffer names a config by its voice.
        forgetFallbacks()
        for config in roster.usable {
            let before = previous.usable(config.id)
            let credentialsChanged = before.map { $0.keyFingerprint != config.keyFingerprint || $0.host != config.host }
                ?? false
            let settingsChanged = before.map {
                $0.config.voice?.requestSettings != config.config.voice?.requestSettings
            } ?? false
            gate.register(
                config.id, host: config.host, tier: config.config.tier,
                hasSucceededBefore: config.config.hasSucceededBefore, isEnabled: true,
                credentialsChanged: credentialsChanged, settingsChanged: settingsChanged,
                healthConfiguration: dependencies.healthConfiguration, now: now)
            if before?.config != config.config { heldForSecrets.remove(config.id) }
        }
        for gone in previous.usable where roster.usable(gone.id) == nil {
            gate.remove(gone.id)
            heldForSecrets.remove(gone.id)
            lastStates[gone.id] = nil
            firstBytes[gone.id] = nil
            measuredSynthesis[gone.id] = nil
        }
        gate.setOrder(roster.usable.map(\.id))
        if let held = heldNextConfigID, roster.usable(held) == nil { heldNextConfigID = nil }
    }

    /// The speeds travel in the demand (design-2 §1.3, requests-6 decision 49): each config
    /// is asked at its own speed (`demand.speeds`, else `demand.rate`), also while no book is
    /// open (the coordinator's demand without a book carries the speeds too). The flights of
    /// another speed are superseded only once a book is open, so that an idle demand does
    /// not take their slots from the speed the listener left.
    func noteSpeeds() {
        if !roster.asks(at: demand.rate, speeds: demand.speeds) {
            roster = roster.at(rate: demand.rate, speeds: demand.speeds)
        }
        if demand.bookID != nil { supersedeFlights() }
    }

    /// The roster's fingerprints changed (a speed, an audio-affecting edit, a config gone):
    /// each flight of a fingerprint that is no longer current gives up its limiter class
    /// slot (design-2 §1.5). It is never canceled: it finishes and is stored under its own
    /// fingerprint, as the Short-term Buffer.
    func supersedeFlights() {
        let current = roster.fingerprints
        // A download's request is of its frozen voice: playback's settings never supersede it.
        for (id, flight) in flights
        where flight.downloadID == nil && !flight.classSlotYielded && !current.contains(flight.config.fingerprint) {
            flight.slot.yieldClassSlot()
            flights[id]?.classSlotYielded = true
        }
    }

    /// One limiter and one ledger per key fingerprint, for the life of the process
    /// (`KeyResources`): a key seen for the first time gets them, a known one gets the
    /// terms its configs set now, and one that no config has any more keeps them.
    func updateKeys() async {
        for (fingerprint, terms) in KeyTerms.byFingerprint(roster.all) {
            if let existing = keys[fingerprint] {
                await existing.apply(terms)
            } else {
                keys[fingerprint] = KeyResources(
                    fingerprint: fingerprint, terms: terms, usageStore: dependencies.usageStore,
                    clock: dependencies.clock, dates: dependencies.dates, diagnostics: dependencies.diagnostics)
            }
        }
        await noteUsagePeriods()
    }

    /// PLAN 6.7 `quotaSuspected`: a quota state is probed on the reset day. A key whose
    /// usage month moved on since it was last looked at (the timer wakes when the earliest
    /// month ends; the return to the foreground and every timer looks too) has each of its
    /// configs told (`CloudGate.quotaResetDayBegan`). A month that changed because the
    /// reset day was edited is no reset day.
    func noteUsagePeriods() async {
        var endsAt: TimeInterval?
        let date = dependencies.dates.now()
        for (fingerprint, resources) in keys {
            let period = await resources.ledger.currentPeriod()
            if let known = usagePeriods[fingerprint], period > known, period.day == known.day {
                for config in roster.all where config.keyFingerprint == fingerprint {
                    gate.quotaResetDayBegan(for: config.id, now: now)
                }
            }
            usagePeriods[fingerprint] = period
            let end = now + max(period.end.timeIntervalSince(date), 0)
            endsAt = min(endsAt ?? end, end)
        }
        usagePeriodsEndAt = endsAt
    }

    // MARK: - Which config playback buys from

    /// PLAN 5.4 and the listener's choice (`VoicePreference`). Network trouble never moves
    /// it (`CloudGate.selection`); a config held for its secrets is passed over like one
    /// whose failure is its own.
    func selectActiveConfig() {
        // Measured at the demand's place: a pass after a move to another book or seek
        // target measures it first (`measureBufferIfStale`).
        let buffered = lastBuffer.storedAheadSeconds
        switch demand.voice {
        case .onDevice:
            activeConfigID = nil
        case .automatic:
            activeConfigID = usableChoice(gate.selection(current: activeConfigID, now: now, bufferedSeconds: buffered))
        case .primaryCloud:
            activeConfigID = usableChoice(gate.selection(current: nil, now: now, bufferedSeconds: buffered))
        case .nextCloud:
            if heldNextConfigID == nil {
                heldNextConfigID = activeConfigID
                    ?? usableChoice(gate.selection(current: nil, now: now, bufferedSeconds: buffered))
            }
            guard let held = heldNextConfigID else {
                activeConfigID = nil
                return
            }
            activeConfigID = isCandidate(held, bufferedSeconds: buffered)
                ? held : usableChoice(gate.selection(current: held, now: now, bufferedSeconds: buffered))
        }
    }

    /// The config `VoicePreference.nextCloud` moves to: one step below the one in use.
    func nextConfigBelowActive() -> String? {
        guard let active = activeConfigID else { return nil }
        return roster.next(below: active, excluding: heldForSecrets)?.id ?? active
    }

    /// Configs above the one in use (all of them while none is) that wait for a probe of
    /// their own (rate limit, quota): a probe is a real piece that playback needs, offered
    /// to them first, so that the first config in the user's order is used again once it
    /// answers (PLAN 5.4, 6.7). None while the listener holds a choice of their own.
    func probeCandidates() -> [ConfigRoster.Usable] {
        guard demand.voice == .automatic || demand.voice == .primaryCloud else { return [] }
        let end = activeConfigID.flatMap { active in roster.usable.firstIndex { $0.id == active } } ?? roster.usable.count
        return roster.usable[..<end].filter { config in
            guard !heldForSecrets.contains(config.id), let state = gate.health(for: config.id)?.state else { return false }
            switch state {
            case .rateLimited, .quotaSuspected, .quotaExhausted: return true
            case .healthy, .authFailed, .configError: return false
            }
        }
    }

    private func isCandidate(_ id: String, bufferedSeconds: TimeInterval) -> Bool {
        guard !heldForSecrets.contains(id), let health = gate.health(for: id) else { return false }
        return !health.failureBelongsToConfig(now: now, bufferedSeconds: bufferedSeconds)
    }

    /// The selection, unless it is held for its secrets: then the next candidate below it,
    /// or the first anywhere.
    private func usableChoice(_ selection: OnlineFallbackSelector.Selection<String>) -> String? {
        guard case .use(let id) = selection else { return nil }
        guard heldForSecrets.contains(id) else { return id }
        let buffered = lastBuffer.storedAheadSeconds
        let ids = roster.usable.map(\.id)
        let start = ids.firstIndex(of: id).map { $0 + 1 } ?? ids.count
        return (ids[start...] + ids[..<start]).first { isCandidate($0, bufferedSeconds: buffered) }
    }

    // MARK: - What the UI is told

    /// PLAN 6.7's state of every config, the one in use and what playback can expect.
    func linkStatus() -> LinkStatus {
        let now = self.now
        let configs = roster.all.map { config -> ConfigLinkStatus in
            if let standing = ConfigRoster.standingState(of: config) {
                return ConfigLinkStatus(configID: config.id, state: standing)
            }
            if heldForSecrets.contains(config.id) { return ConfigLinkStatus(configID: config.id, state: .secretsUnavailable) }
            guard let state = gate.state(for: config.id, now: now) else {
                return ConfigLinkStatus(configID: config.id, state: .unusable)
            }
            var retry: TimeInterval?
            if case .rateLimited = state, let until = gate.health(for: config.id)?.rateLimitEndsAt {
                retry = max(0, (until - now).rounded(.up))
            }
            return ConfigLinkStatus(configID: config.id, state: LinkState(state), retryInSeconds: retry)
        }
        let active = activeConfigID.flatMap(roster.usable)
        let shown = active?.id ?? roster.all.first(where: \.isEnabled)?.id
        let outlook: CloudOutlook = if roster.all.isEmpty {
            .unavailable(.noConfig)
        } else if demand.voice == .onDevice {
            .unavailable(.onDeviceVoiceChosen)
        } else if active == nil {
            .unavailable(.noUsableConfig)
        } else if storeBlockedUntil != nil {
            .unavailable(.audioStoreUnavailable)
        } else {
            .expected
        }
        let shownStatus = shown.flatMap { id in configs.first { $0.configID == id } }
        let shownHost = shown.flatMap(roster.usable)?.host
        let rateLimitOutlastsBuffer = shownStatus?.state == .rateLimited
            && (shownStatus?.retryInSeconds.map { !$0.isFinite || $0 > lastBuffer.storedAheadSeconds } ?? true)
        return LinkStatus(
            activeConfigID: active?.id, activeVoice: active?.fingerprint,
            state: shownStatus?.state, configs: configs,
            outlook: outlook, networkUnavailableReason: latestReport?.unavailableReason,
            lostInLastHour: gate.lostInWindow(now: now), path: playabilityPath,
            failedCheckInDegraded: shownStatus?.state == .degraded && shownHost.map(failedCheckHosts.contains) == true,
            rateLimitOutlastsBuffer: rateLimitOutlastsBuffer, voiceSwitch: demand.voiceSwitch)
    }

    /// The path as Play First reads it (`LinkStatus.path`): what the gate does with the
    /// latest report. Unproven before a report and while a re-created monitor has not
    /// reported; a satellite-only path is never used; "no path" is offline, except where
    /// the gate's policy treats it as unproven (the simulator).
    var playabilityPath: CloudPlayability.Path {
        guard let report = latestReport, !awaitsPathReport else { return .unproven }
        if report.isUltraConstrained { return .satelliteOnly }
        switch report.path {
        case .unknown: return .unproven
        case .none: return dependencies.gatePolicy.treatNoPathAsDegraded ? .unproven : .offline
        case .available: return .usable
        }
    }

    /// Sends `.link` when it changed, and a `CloudStateDiagnostic` for every config whose
    /// state of PLAN 6.7 changed.
    func publishLink() {
        let now = self.now
        var stateChanged = false
        for config in roster.usable {
            guard let state = gate.state(for: config.id, now: now) else { continue }
            if let before = lastStates[config.id], !Self.sameState(before, state) {
                dependencies.diagnostics.record(.cloudState(CloudStateDiagnostic(configID: config.id, from: before, to: state)))
                stateChanged = true
            }
            lastStates[config.id] = state
        }
        // Every change of a config's state is saved, so a relaunch keeps a suspected quota
        // and the 429 run (design-3 §6.4).
        if stateChanged { saveLinkMemory() }
        let link = linkStatus()
        guard link != lastLink else { return }
        lastLink = link
        hub.yield(.link(link))
    }

    /// The same state of PLAN 6.7; a rate limit with a new wait is the same state.
    private static func sameState(_ lhs: CloudState, _ rhs: CloudState) -> Bool {
        switch (lhs, rhs) {
        case (.rateLimited(_, let first), .rateLimited(_, let second)): first == second
        default: lhs == rhs
        }
    }
}
