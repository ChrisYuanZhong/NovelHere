import Foundation
import Listening
import ListeningContracts
import ListeningShared
import Testing
@testable import NovelHere

/// The player's health row and a config's status show only what the listener can act on
/// (decision 55): the network states, which NovelHere retries itself, show nothing and offer
/// no retry tap.
@MainActor struct CloudStatusTextTests {
    nonisolated static let networkStates: [LinkState] = [.healthy, .offline, .degraded, .recovering, .serverTrouble, .rateLimited]
    nonisolated static let retriedStates: [LinkState] = [.quotaSuspected, .quotaExhausted, .authFailed, .configError, .secretsUnavailable]

    private func link(_ state: LinkState?, outlook: CloudOutlook = .expected) -> LinkStatus {
        LinkStatus(activeConfigID: "c", state: state, outlook: outlook)
    }

    @Test(arguments: networkStates)
    func aNetworkStateShowsNoRowAndNoRetry(state: LinkState) {
        let status = link(state)
        #expect(status.attentionText(awaitingConsent: false, hasConfigs: true) == nil)
        #expect(!status.offersRetry(awaitingConsent: false))
        #expect(state.attentionText == nil)
    }

    @Test(arguments: retriedStates)
    func aStateTheListenerCanFixShowsWithRetry(state: LinkState) {
        let status = link(state)
        #expect(status.attentionText(awaitingConsent: false, hasConfigs: true) != nil)
        #expect(status.offersRetry(awaitingConsent: false))
    }

    @Test func aMissingKeyShowsWithoutRetry() {
        let status = link(.missingKey)
        #expect(status.attentionText(awaitingConsent: false, hasConfigs: true) != nil)
        #expect(!status.offersRetry(awaitingConsent: false))
    }

    @Test func noStateYetShowsNothing() {
        #expect(link(nil).attentionText(awaitingConsent: false, hasConfigs: true) == nil)
    }

    @Test func aChoiceIsNoProblem() {
        let none = LinkStatus(outlook: .unavailable(.noConfig))
        #expect(none.attentionText(awaitingConsent: false, hasConfigs: false) == nil)
        let onDevice = LinkStatus(outlook: .unavailable(.onDeviceVoiceChosen))
        #expect(onDevice.attentionText(awaitingConsent: false, hasConfigs: true) == nil)
        #expect(!onDevice.offersRetry(awaitingConsent: false))
    }

    @Test func storageConfigsAndConsentStillShow() {
        let full = LinkStatus(outlook: .unavailable(.audioStoreUnavailable))
        #expect(full.attentionText(awaitingConsent: false, hasConfigs: true) != nil)
        #expect(full.offersRetry(awaitingConsent: false))

        // Configs stored, all switched off: the scheduler's "no config" means none can be used.
        let allOff = LinkStatus(outlook: .unavailable(.noConfig))
        #expect(allOff.attentionText(awaitingConsent: false, hasConfigs: true) != nil)

        let unusable = link(.offline, outlook: .unavailable(.noUsableConfig))
        #expect(unusable.attentionText(awaitingConsent: false, hasConfigs: true) != nil)
        #expect(!unusable.offersRetry(awaitingConsent: false))

        let consent = link(.degraded)
        #expect(consent.attentionText(awaitingConsent: true, hasConfigs: true) != nil)
        #expect(!consent.offersRetry(awaitingConsent: true))
    }

    @Test(arguments: networkStates)
    func aConfigRowSaysNothingOfTheNetwork(state: LinkState) {
        var config = VoiceEditorDraftTests.saved()
        config.link = ConfigLinkStatus(configID: config.id, state: state)
        #expect(config.statusText(hasCloudConsent: true) == nil)
    }

    @Test func aConfigRowSaysARejectedKey() {
        var config = VoiceEditorDraftTests.saved()
        config.link = ConfigLinkStatus(configID: config.id, state: .authFailed)
        #expect(config.statusText(hasCloudConsent: true) != nil)
    }

    /// A permission the listener turned off in the Settings app is said, with the link
    /// there (PLAN 6.7 rule 1); a request's own restriction is the app's setting.
    @Test(arguments: NetworkUnavailableReason.allCases)
    func aRefusedPermissionIsSaid(reason: NetworkUnavailableReason) {
        switch reason {
        case .cellularDenied, .wifiDenied, .localNetworkDenied: #expect(reason.settingsText != nil)
        case .vpnInactive, .requestForbidsCellular, .requestForbidsExpensive, .requestForbidsConstrained:
            #expect(reason.settingsText == nil)
        }
    }
}
