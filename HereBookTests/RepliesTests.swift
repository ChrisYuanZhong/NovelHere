import Foundation
import ListeningShared
import Testing
@testable import HereBook

/// What Siri says after the sleep timer and voice shortcuts (English, the source language).
struct RepliesTests {
    private func english(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = Locale(identifier: "en_US")
        return String(localized: resource)
    }

    @Test func sleepTimerReplies() {
        #expect(english(SleepTimerOption.off.reply(in: Locale(identifier: "en_US"))) == "Sleep timer off.")
        #expect(english(SleepTimerOption.endOfChapter.reply(in: Locale(identifier: "en_US"))) == "HereBook will stop at the end of this chapter.")
        #expect(english(SleepTimerOption.fifteenMinutes.reply(in: Locale(identifier: "en_US"))) == "HereBook will stop in 15 minutes.")
        #expect(english(SleepTimerOption.sixtyMinutes.reply(in: Locale(identifier: "en_US"))) == "HereBook will stop in 1 hour.")
    }

    /// A cloud choice with no cloud voice to be had says so instead of pretending.
    @Test func aCloudChoiceWithoutACloudVoiceSaysSo() {
        for reason in [CloudUnavailableReason.noConfig, .noUsableConfig, .audioStoreUnavailable] {
            for option in [VoiceOption.primaryCloud, .nextCloud, .automatic] {
                #expect(english(option.reply(outlook: .unavailable(reason)))
                    == "No cloud voice is available, so the on-device voice reads.")
            }
        }
        #expect(english(VoiceOption.onDevice.reply(outlook: .unavailable(.noConfig))) == "Using the on-device voice.")
    }

    @Test func voiceReplies() {
        #expect(english(VoiceOption.primaryCloud.reply(outlook: .expected)) == "Using the primary cloud voice.")
        #expect(english(VoiceOption.nextCloud.reply(outlook: .expected)) == "Using the next cloud voice.")
        #expect(english(VoiceOption.automatic.reply(outlook: .expected)) == "Choosing the voice automatically.")
        // Leaving the on-device voice the listener chose is a real switch.
        #expect(english(VoiceOption.primaryCloud.reply(outlook: .unavailable(.onDeviceVoiceChosen)))
            == "Using the primary cloud voice.")
    }
}
