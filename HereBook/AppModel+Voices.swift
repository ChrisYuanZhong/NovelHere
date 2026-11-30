import Foundation
import Listening
import OSLog

// The voice lists of the Azure setup and the voice editor (design-2 §7.4 "Cache"), and the
// warm-up the player screens ask for (design-2 §2.6 F2).
extension AppModel {
    /// A region's voice list: the one fetched in this process, else the one the facade kept
    /// on disk (read once, then held here); nil when neither exists. Nothing is fetched.
    func voiceCatalog(host: String) async -> AzureVoiceCatalog? {
        if let catalog = voiceCatalogs[host] { return catalog }
        #if DEBUG
            // `-HBSeedVoiceList 1` (live run D): the editor learns a saved voice's styles and
            // languages from the saved public list, so no voice-list request is spent.
            if defaults.bool(forKey: "HBSeedVoiceList") {
                let seeded = AzureVoiceCatalog(host: host, fetchedAt: .now, voices: DebugVoices.savedVoiceList())
                voiceCatalogs[host] = seeded
                VoicesLog.logger.info("Voice list for \(host, privacy: .public) seeded from the saved public list; nothing sent")
                return seeded
            }
        #endif
        guard let stored = await services.cachedAzureVoices(host: host) else { return nil }
        voiceCatalogs[host] = voiceCatalogs[host] ?? stored
        return voiceCatalogs[host]
    }

    /// A list just fetched (the setup's check, Refresh): the pickers show it from now on.
    func keep(_ catalog: AzureVoiceCatalog) {
        voiceCatalogs[catalog.host] = catalog
    }

    /// 听书 or the full player shows `bookID`: if its Play would ask a cloud voice, the
    /// connection is warmed with a free, keyless check (`HereBookServices.prepareToPlay`;
    /// nothing without consent and a usable voice).
    func prepareToPlay(bookID: String, from screen: String) async {
        #if DEBUG
            VoicesLog.logger.info("Prepare to play: \(screen, privacy: .public) shows a book (consent \(self.cloudConsent != nil, privacy: .public))")
        #endif
        await services.prepareToPlay(bookID: bookID)
    }
}

#if DEBUG
    enum VoicesLog {
        nonisolated static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "Voices")
    }
#endif
