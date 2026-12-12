import Foundation
import ListeningShared
import Testing
@testable import NovelHere

/// What Siri says after the sleep timer and voice shortcuts (English, the source language).
struct RepliesTests {
    private func english(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = Locale(identifier: "en_US")
        return String(localized: resource)
    }

    @Test func sleepTimerReplies() {
        func reply(_ option: SleepTimerOption) -> String {
            english(SleepTimerOption.reply(to: option.setting, in: Locale(identifier: "en_US")))
        }
        #expect(reply(.off) == "Sleep timer off.")
        #expect(reply(.endOfChapter) == "NovelHere will stop at the end of this chapter.")
        #expect(reply(.fifteenMinutes) == "NovelHere will stop in 15 minutes.")
        #expect(reply(.sixtyMinutes) == "NovelHere will stop in 1 hour.")
    }

    /// With Count Only Listening Time on (decision 119) a minutes timer's reply says the
    /// minutes are minutes of listening (set while nothing plays, it waits for playback); the
    /// other replies stay.
    @Test func listeningOnlySleepTimerReplies() {
        func reply(_ option: SleepTimerOption) -> String {
            english(SleepTimerOption.reply(to: option.setting, countsListeningOnly: true, in: Locale(identifier: "en_US")))
        }
        #expect(reply(.fifteenMinutes) == "NovelHere will stop after 15 minutes of listening.")
        #expect(reply(.sixtyMinutes) == "NovelHere will stop after 1 hour of listening.")
        #expect(reply(.off) == "Sleep timer off.")
        #expect(reply(.endOfChapter) == "NovelHere will stop at the end of this chapter.")
    }

    /// A cloud choice with no cloud voice to be had says so instead of pretending.
    @Test func aCloudChoiceWithoutACloudVoiceSaysSo() {
        for reason in [CloudUnavailableReason.noConfig, .noUsableConfig, .audioStoreUnavailable] {
            for option in [VoiceOption.primaryCloud, .nextCloud, .automatic] {
                #expect(english(option.reply(outlook: .unavailable(reason)))
                    == "No server voice is available, so the on-device voice reads.")
            }
        }
        #expect(english(VoiceOption.onDevice.reply(outlook: .unavailable(.noConfig))) == "Using the on-device voice.")
    }

    @Test func voiceReplies() {
        #expect(english(VoiceOption.primaryCloud.reply(outlook: .expected)) == "Using the primary server voice.")
        #expect(english(VoiceOption.nextCloud.reply(outlook: .expected)) == "Using the next server voice.")
        #expect(english(VoiceOption.automatic.reply(outlook: .expected)) == "Choosing the voice automatically.")
        // Leaving the on-device voice the listener chose is a real switch.
        #expect(english(VoiceOption.primaryCloud.reply(outlook: .unavailable(.onDeviceVoiceChosen)))
            == "Using the primary server voice.")
    }

    /// With the on-device voice chosen the scheduler does not look at the configs: when none
    /// can be used, a cloud choice still says no server voice reads
    /// (audit app-downloads-intents-root-bugs#5).
    @Test func leavingTheOnDeviceVoiceWithNoUsableConfigSaysSo() {
        let chosen = CloudOutlook.unavailable(.onDeviceVoiceChosen)
        let unusable = LinkStatus(
            configs: [ConfigLinkStatus(configID: "a", state: .missingKey), ConfigLinkStatus(configID: "b", state: .unusable)],
            outlook: chosen)
        #expect(english(VoiceOption.primaryCloud.reply(link: unusable)) == "No server voice is available, so the on-device voice reads.")
        #expect(english(VoiceOption.onDevice.reply(link: unusable)) == "Using the on-device voice.")
        let usable = LinkStatus(
            configs: [ConfigLinkStatus(configID: "a", state: .missingKey), ConfigLinkStatus(configID: "b", state: .healthy)],
            outlook: chosen)
        #expect(english(VoiceOption.nextCloud.reply(link: usable)) == "Using the next server voice.")
    }
}
