#if DEBUG
import CoreModel
import Foundation
import Listening
import ListeningContracts
import ListeningCoordinator
import OSLog

/// Automation for simulator test runs, read from launch arguments (which land in
/// `UserDefaults`). Debug builds only: none of this exists in a Release build.
///
/// | Argument | Effect |
/// |---|---|
/// | `-NHResetData 1` | Deletes everything under Application Support (database, audio, books) and the first-run flag before the launch. Keychain items stay (the launch then removes those no config names). The launch is a fresh install's: it adds the sample books and the tutorial (decisions 116, 122), the tutorial last, before `-NHImportBook`'s book, which so stays the newest. |
/// | `-NHGrantConsent 1` | Gives the cloud consent after the launch. |
/// | `-NHAddAzureVoice <absolute path>` | Adds each Azure voice of that config file (the stored-config format with a real key, `TestFixtures/azure-tts.local.json`) with Add Voice (`LocalAzureFixture`, decision 87), turned on also under `-NHVoiceListStub` (the key is real), unless a voice with its key, host and voice is listed already, so a relaunch adds none. Nothing of the file is logged. |
/// | `-NHImportBook <absolute path>` | Imports that book file. |
/// | `-NHPageTurn slide\|curl\|none\|scroll\|infiniteScroll` | Sets the stored appearance's page turn (the rest of it as stored) before the reader opens. |
/// | `-NHOpenFirstBook 1` | Opens the newest book in the reader (after `-NHResetData` with no `-NHImportBook`: the tutorial). |
/// | `-NHScrollBench 1` | Runs the scrolling reader's bench once, two seconds after its text first comes to rest (`ScrollBench`; log category ScrollBench). |
/// | `-NHScrollBenchScrub 1` | With `-NHScrollBench 1`: the bench adds a scrub phase after its jumps (the place's chapter scrubbed 0 → 1 over 1 s, back to 0.3 over 0.5 s, then to 1 within 0.1 s, at 120 events a second, then a slow drag back for 1 s, a pixel of the track every 67 ms; frames behind the slider, the slow drag's move per frame and still frames, blank-slice frames, slices drawn at once per frame, renders canceled; log category ScrollBench). |
/// | `-NHPagedBenchScrub 1` | In a paged turn: two seconds after the reader first comes to rest, a fast and a slow scrub driven through the reader's model as the bottom bar does (`PagedScrubBench`; turns animated and at once, their main-thread start time and duration, dropped frames, main-thread busy time, the wait from the finger's stop to the slider's page; log category PagedBench). |
/// | `-NHPlay 1` | Starts playback once a book is open. |
/// | `-NHStopAfter <seconds>` | After `-NHPlay`: that many seconds later, the open book is stopped once as the mini player's Stop does (`stopOpenBook(from: .miniPlayer)`, decision 68; log category Player). |
/// | `-NHRemotePlayAfter <seconds>` | That many seconds after the launch automation, one remote play reaches the coordinator as the lock screen's would (`services.handle(.remoteCommand(.play))`), also with the app in the background (decision 68's remote gate, decision 69's reveal at once; log category DebugLaunch). |
/// | `-NHOpenReaderPlayer 1\|large` | 3 s after the reader's text first shows: shows the bars and opens the reader's player as the headphones do (`large`: at the large detent), once per launch; log category Reader: the sheet's top and whether it counts, the player reveal, each follow with its band, line and target; category Player: the compact height (column, bar, cap). |
/// | `-NHAddReplacement <kind>:<find>=<replacement>` | Right after `-NHOpenFirstBook`: commits that replacement for the newest book as the Replacements page saves one (decision 121), unless the book has one that does the same. `<kind>` is `text`, `pronunciation`, `regex-text` or `regex-pronunciation`; Find is everything up to the last `=`, untrimmed; nothing after the `=` deletes. Several rules: one per line of the value (`AppModel+DebugReplacements`; log category DebugLaunch: counts only). |
/// | `-NHAddReplacementAfter <seconds>` | With `-NHAddReplacement`: the rules are committed that many seconds later, so the open reader is seen taking the new text. |
/// | `-NHOpenContents contents\|bookmarks\|search\|replacements[:new-text\|:new-pronunciation\|:first\|:guide]` | 3 s after the reader's text first shows: opens the contents sheet on that segment, once per launch; on the replacements, optionally with the editor for a new rule, the editor of the first rule, or the guide pushed over the page. |
/// | `-NHInitialTab library\|listen\|settings` | The tab shown first. |
/// | `-NHShowFirstRun 1` | Shows the first-run screen whatever the library holds. |
///
/// They run in this order after the launch, after the font report (below): consent, voice,
/// book, page turn, reader, replacements, play.
///
/// The fonts' harnesses (`AppModel+DebugFonts`, design-2 §5.2):
///
/// | Argument | Effect |
/// |---|---|
/// | `-NHFontDownloadFail 1` | Before the launch: every font match shows about 4 s of progress, then fails as a connection failure (Cancel Download, and the download's failure alert); nothing is contacted. |
/// | `-NHFontDownloadFail stall` | Before the launch: every font match begins a download and then only stalls, never ending, as CoreText does while iOS holds a download; nothing is contacted. |
/// | `-NHFontNetwork cellular\|lowdata\|offline` | Before the launch: the fonts see that network instead of the real one (what a row that makes no progress waits for, how a failure reads). |
/// | `-NHFontAllowCellular 1` | Before the launch: font matches add CoreText's private cellular attribute to their descriptor (decision 32's device check). |
/// | `-NHFontReport 1\|probe` | First in the launch automation: logs what the process can see of the fonts (category FontReport) and writes it to Library/Caches/font-report.txt; `probe` also asks Apple's font catalog about each catalog family not on the device, downloading nothing. |
/// | `-NHDownloadFont <family>[,<family>…]` | Right after the font report: starts a download of each named catalog family, as a tap on its row would (log category Fonts: every matching state with its progress numbers). |
///
/// The listening and setup harnesses, in the order they act (`AppModel+DebugListening`,
/// simulator only, and `AppModel+DebugVoices`):
///
/// | Argument | Effect |
/// |---|---|
/// | `-NHAzureBudgetReset 1` | Before the launch: removes the DEBUG spend guard's stored remainder (the guard is off). |
/// | `-NHAzureBudget requests:characters` | Before the launch: arms the spend guard of the live Azure runs, only when no remainder is stored; otherwise ignored, and the remainder is logged. Persistent across launches; `-NHResetData` does not touch it. |
/// | `-NHRequestSizeOverride n` | Before the launch: every config's later requests are at most n characters (150 on live runs, 300 on download runs). |
/// | `-NHAheadTargetOverride s` | Before the launch: the ahead buffer is s seconds of listening (30 on live runs). |
/// | `-NHLoseAudioOutput s[:stays]` | Before the launch: s seconds after a play, the renderer's output unit is stopped behind the engine's back, with nothing reported (the engine pauses itself in the iOS simulator), as the simulator lost its output when the Mac's output device changed; a later start of that engine or its player brings nothing back. Once; with `stays`, every graph that plays after it loses its output at once, as in the simulator until a relaunch (log category Playback). |
/// | `-NHVoiceListStub ok\|401\|offline\|429\|dns\|nonjson` | Right after the launch: every one-off call (voice list, Refresh, Play Sample, the region check) is answered by the stub after the consent check; nothing is sent. A voice the setup adds under it (a made-up key) is saved turned off; `-NHAddAzureVoice`'s voices are not. |
/// | `-NHVerifyVoices 1` | After consent and `-NHAddAzureVoice`: one voice-list fetch through the setup's path (the first Azure config's key, or a made-up key under the stub); logs the count, the key ID and the requests sent. |
/// | `-NHFakeActiveVoice fixed` | After play: every snapshot reports a Fixed Speed voice (`SpeedSupport.fixed`). |
/// | `-NHMeasureLocalRates 1` | After play: renders one fixed Chinese sentence with the zh-CN on-device voice at utterance rates 0.30 … 1.00 and logs each duration and multiplier (`LocalSpeechRate.table`). No request. |
/// | `-NHSetRateAfter seconds:rate` | After play: sets the speed that many seconds after playback started (a release, as the lock screen's rate change). |
/// | `-NHSeedVoiceList 1` | When the voice editor needs a region's voice list and none was fetched or cached, it uses the saved public list (`DebugVoices.savedVoiceList()`) in memory; nothing is sent (live run D). |
///
/// The download engine's harnesses (`AppModel+DebugDownloads`, plan 7.3):
///
/// | Argument | Effect |
/// |---|---|
/// | `-NHDownloadCapCharacters n` | Before the launch: every download's range ends at the first sentence end at or after n TTS characters. |
/// | `-NHInjectDownloadFault 429:n` | Before the launch: the next n download requests settle as a synthetic 429 in the scheduler; nothing is sent. |
/// | `-NHFakeContinuedTask 1` | Before the launch: the background task is a fake that attaches after `-NHFakeContinuedTaskAttachDelay s` (default 1) and expires `-NHFakeContinuedTaskExpiry s` after attaching. |
/// | `-NHFakePath offline\|satellite\|online@s[,…]` | Before the launch: the path monitor reports no path or a satellite-only one from s seconds after the launch, and the real path again from `online` (C20: the Mac's network is never touched). |
/// | `-NHPlayFirst current\|downloads\|buffer,current,downloads` | Before the automation's play: saves Play First's order (`current` the default, `downloads` Downloads first, or a comma list); logs each change of the playing source and notice. |
/// | `-NHDownloadHours h` | Last in the launch automation: downloads h hours of the newest book (Wi-Fi only, no notifications). |
/// | `-NHPostDownloadNotification downloaded\|paused[@s]` | Last in the launch automation: asks for notification permission if never asked, then schedules that download notification s seconds later (default 5), with the newest download's identifier, so a tap on it can be tried with the app in the background. |
///
/// The downloads' and Play First's UI previews, read by their views (`DownloadsDebug`,
/// `NoticeDebug`) from `UserDefaults` when they appear, not by the launch automation:
///
/// | Argument | Effect |
/// |---|---|
/// | `-NHDownloadStates 1` | The Downloads list, 听书's Downloads section, the library rings, the book's Details row and Settings → Storage show fake downloads in every state and wait (no network, nothing stored, nothing sent); their actions only change the fakes (`DownloadsDebug`). With `-NHFakeContinuedTask 0`, background time counts as unavailable; with `-NHFakeContinuedTask none`, the active fakes run only while NovelHere is open and Keep Downloading in Background shows (decision 115). |
/// | `-NHShowNotice <kind>` | UI-only preview, no playback: the Play First notice shows in the full player, 听书 and the reader's footer band for 6 s each time one of them appears, and the voice row shows "From download · Xiaoxiao 1.2×" (for the buffer kinds "From short-term buffer · Xiaoxiao 1×"). Kinds: `startsAfterDownload`, `startsAfterDownloadVoice`, `downloadBypassed`, `downloadBypassedVoice`, `offline`, `outOfQuota`, `startsAfterBuffer`, `startsAfterBufferVoice`, `offlineBuffer`, `outOfQuotaBuffer` (log category NoticeDebug). |
/// | `-NHShowClearQuestion bytes` | UI-only: when the speed popover closes on a cloud voice with a book open, the clear question (requests-6 decision 50) shows as if that many bytes were buffered at other speeds, whatever the speed; Clear still removes only what is really there. |
/// | `-NHShowNoticeHold 1` | With `-NHShowNotice`: the notice stays until Dismiss, as under VoiceOver or Switch Control (which the simulator lacks). |
/// | `-NHNoticeAXProbe list\|invoke` | 3 s after a screen with the notice appears: logs every accessibility element with custom actions (label, action names); `invoke` also performs the "Play First" action of the status line's element, as VoiceOver's actions rotor would (log category NoticeDebug). |
enum DebugLaunch {
    fileprivate static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "DebugLaunch")
    /// The reset runs once per process, not again on a retried launch.
    private static var hasReset = false

    static func initialTab(_ defaults: UserDefaults) -> AppTab? {
        defaults.string(forKey: "NHInitialTab").flatMap(AppTab.init(rawValue:))
    }

    static func forcesFirstRun(_ defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: "NHShowFirstRun")
    }

    static func runsScrollBench(_ defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: "NHScrollBench")
    }

    /// The reader's player has been opened by `-NHOpenReaderPlayer` in this process.
    private static var hasOpenedReaderPlayer = false

    /// `-NHOpenReaderPlayer 1|large`: the height to open the reader's player at, the first
    /// time it is asked in this process; nil without the argument, or once asked.
    static func readerPlayerOpening(_ defaults: UserDefaults) -> PlayerDetent? {
        guard !hasOpenedReaderPlayer, let value = defaults.string(forKey: "NHOpenReaderPlayer"), !value.isEmpty, value != "0"
        else { return nil }
        hasOpenedReaderPlayer = true
        return value == "large" ? .large : .compact
    }

    static func resetDataIfAsked(_ defaults: UserDefaults) {
        guard defaults.bool(forKey: "NHResetData"), !hasReset else { return }
        hasReset = true
        let files = FileManager.default
        if let support = try? files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false),
           let items = try? files.contentsOfDirectory(at: support, includingPropertiesForKeys: nil) {
            for item in items { try? files.removeItem(at: item) }
        }
        defaults.removeObject(forKey: AppModel.firstRunDismissedKey)
        defaults.removeObject(forKey: "readerTutorialStep")
        defaults.removeObject(forKey: "readerBarControls")
        defaults.removeObject(forKey: "readerShowsHeadphones")
        defaults.removeObject(forKey: "readerShowsSkipButtons")
        defaults.removeObject(forKey: "readerBarSkipButtonsAlongside")
        defaults.removeObject(forKey: "readerBarChapterButtons")
        defaults.removeObject(forKey: "readerBarTurnedOnOrder")
        logger.info("Application Support data deleted")
    }

    /// `-NHAddAzureVoice`: each Azure voice of the file with its key, added with Add Voice
    /// unless it is listed already (`NovelHereServices.addFixtureVoices`). Logs counts and
    /// failures only.
    static func addAzureVoices(atPath path: String, into services: NovelHereServices) async {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            logger.error("Add voice: the file couldn't be read")
            return
        }
        let result = await services.addFixtureVoices(data)
        for failure in result.failures {
            logger.error("Add voice failed: \(AzureSetupText.message(failure), privacy: .public)")
        }
        logger.info("Voices added: \(result.added), already listed: \(result.alreadyListed)")
    }
}

extension AppModel {
    func runDebugLaunch(_ services: NovelHereServices) async {
        await DebugFonts.reportIfAsked(
            defaults, remembered: fontDownloads.remembered, readerFamily: fontDownloads.readerFamily)
        DebugFonts.downloadIfAsked(defaults, model: self)
        installDebugVoiceStub(services)
        if defaults.bool(forKey: "NHGrantConsent") {
            try? await services.giveCloudConsent()
        }
        if let path = defaults.string(forKey: "NHAddAzureVoice") {
            await DebugLaunch.addAzureVoices(atPath: path, into: services)
        }
        await verifyVoicesIfAsked(services)
        if let path = defaults.string(forKey: "NHImportBook") {
            await importBook(at: URL(fileURLWithPath: path))
        }
        if let raw = defaults.string(forKey: "NHPageTurn"), let turn = PageTurn(rawValue: raw) {
            // The stored appearance, not the defaults, keeps everything but the page turn.
            var appearance = await services.currentReaderAppearance() ?? readerAppearance
            // The model's mirror takes the stored value first (`follow`); set before that, the
            // change would be shown over by it while the save goes through (seen).
            var waits = 0
            while readerAppearance != appearance, waits < 100 {
                waits += 1
                try? await Task.sleep(for: .milliseconds(20))
            }
            appearance.pageTurn = turn
            setReaderAppearance(appearance)
        }
        if defaults.bool(forKey: "NHOpenFirstBook") {
            if let newest = await services.currentBooks()?.first { await openReader(bookID: newest.id) }
        }
        await addDebugReplacementsIfAsked(services)
        await applyDebugPlayFirst(services)
        if defaults.bool(forKey: "NHPlay"), services.coordinator.snapshot.book != nil {
            _ = try? await services.coordinator.play()
        }
        runDebugStopIfAsked(services)
        #if targetEnvironment(simulator)
            await runDebugListening(services)
        #endif
        await runDebugDownloads(services)
    }
}
extension AppModel {
    /// `-NHStopAfter <seconds>` and `-NHRemotePlayAfter <seconds>` (decision 68): each once,
    /// that many seconds from now, in a task of its own (the automation goes on).
    fileprivate func runDebugStopIfAsked(_ services: NovelHereServices) {
        if let seconds = defaults.string(forKey: "NHStopAfter").flatMap(Double.init), seconds >= 0 {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                DebugLaunch.log("Debug: Stop from the mini player")
                await self?.stopOpenBook(from: .miniPlayer)
            }
        }
        if let seconds = defaults.string(forKey: "NHRemotePlayAfter").flatMap(Double.init), seconds >= 0 {
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                DebugLaunch.log("Debug: a remote play")
                await services.handle(.remoteCommand(.play))
            }
        }
    }
}

extension DebugLaunch {
    /// A line in the automation's log (category DebugLaunch).
    static func log(_ message: StaticString) {
        logger.info("\(message.description, privacy: .public)")
    }
}
#endif
