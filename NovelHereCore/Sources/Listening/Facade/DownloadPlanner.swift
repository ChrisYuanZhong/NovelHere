import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningScheduler
import ListeningShared
import Storage
import TTSConfig
import TTSControl
import TTSPlanning

// The Download sheet's plan and estimate (design-3 §3.3-3.5, §9): where a download starts,
// the voice it is made with (frozen), its speed, its failover voices, and the range and
// figures for a listening time. The rules are pure (`DownloadPlanner`); the reads are in the
// `NovelHereServices` extension below, which the downloads API (`NovelHereServices+Downloads`)
// and the runner call.

/// The pure rules of the Download sheet's plan (design-3 §3.3-3.5).
enum DownloadPlanner {
    /// A saved position mapped to the start of the sentence that holds it.
    struct Placed: Sendable, Equatable {
        var kind: DownloadPlan.Start.Kind
        var position: TextPosition
        var updatedAt: Date?
    }

    // MARK: Where it starts (design-3 §3.3)

    /// The start choices and the default: both positions when they map to different
    /// sentences (a menu), the listening position the default whenever the book has one
    /// (decision 68: a book with a listening position opens and plays there); one position
    /// when there is one, or when both are on the same sentence (the listening one names it);
    /// the beginning when there is none.
    static func starts(listening: Placed?, reading: Placed?, beginning: Placed) -> (starts: [Placed], defaultKind: DownloadPlan.Start.Kind) {
        switch (listening, reading) {
        case (nil, nil):
            return ([beginning], .beginning)
        case (let one?, nil), (nil, let one?):
            return ([one], one.kind)
        case (let listening?, let reading?):
            if listening.position == reading.position { return ([listening], listening.kind) }
            return ([listening, reading], listening.kind)
        }
    }

    // MARK: The voice (design-3 §3.4)

    /// One config as the sheet and a failover choose from.
    struct VoiceCandidate: Sendable, Equatable {
        var configID: String
        var displayName: String
        var voice: CloudVoiceConfig
        /// The key's non-secret fingerprint.
        var keyFingerprint: String
        var tier: ConfigTier
        /// Counted characters per month; used only when the tier may have one.
        var monthlyAllowance: Int
        /// The later request size (a download uses no ramp).
        var requestSize: Int
        /// The voice's Requests per Minute and Requests at Once (nil: no cap), which the
        /// key's limiter honors (decision 96).
        var requestsPerMinute: Int = ProviderLimitDefaults.requestsPerMinute
        var maxRequestsAtOnce: Int?
        /// The config's state as the scheduler last told it; nil before.
        var state: LinkState?
        /// Enabled, with a key and a shape this build can use (consent is checked once, for
        /// all).
        var isUsable: Bool

        /// The key has a monthly allowance: false for Standard S0, and for a voice with the
        /// allowance off.
        var hasMonthlyAllowance: Bool { tier != .s0 }
    }

    /// The states a download does not start on when another voice can (design-3 §3.4): it
    /// would sit in 429s for minutes before the failover.
    static let outStates: Set<LinkState> = [.quotaSuspected, .quotaExhausted, .authFailed, .configError]

    /// The voice by the gate's rule (design-3 §3.4): the config playback uses now when it is
    /// usable and not out; else the first usable config in the user's order that is not out;
    /// else the first usable one, flagged "may be out of quota". Nil with no
    /// usable config.
    static func chooseVoice(
        _ configs: [VoiceCandidate], activeConfigID: String?
    ) -> (candidate: VoiceCandidate, mayBeOut: Bool)? {
        let usable = configs.filter(\.isUsable)
        func isIn(_ candidate: VoiceCandidate) -> Bool { candidate.state.map { !outStates.contains($0) } ?? true }
        if let active = usable.first(where: { $0.configID == activeConfigID }), isIn(active) { return (active, false) }
        if let first = usable.first(where: isIn) { return (first, false) }
        return usable.first.map { ($0, true) }
    }

    /// The voice frozen for a download at `speedSetting` (design-3 §3.4): the config's audio
    /// settings with `serverRate` for the job speed, which is 1 for a Fixed Speed voice and
    /// otherwise the setting on the 0.05 grid within the voice's range; the fingerprint
    /// every piece of it gets.
    static func frozenVoice(
        configID: String, displayName: String, voice: CloudVoiceConfig, speedSetting: Double, mayBeOut: Bool = false
    ) -> DownloadPlan.Voice {
        let isFixedSpeed = !voice.supportsSpeed
        let speed = DownloadPace.speed(setting: speedSetting, isFixedSpeed: isFixedSpeed, range: voice.speedRange)
        let synthesis = voice.atSpeed(speed)
        return DownloadPlan.Voice(
            configID: configID, displayName: displayName, synthesis: synthesis, fingerprint: synthesis.fingerprint,
            isFixedSpeed: isFixedSpeed, mayBeOutOfQuota: mayBeOut)
    }

    /// The voices a quota failover would move to, in the user's order (design-3 §6.5 by
    /// `DownloadFailover.candidates`): not on a failed key, able to make the speed, not
    /// tried, speaking the book's language.
    static func failoverCandidates(
        _ configs: [VoiceCandidate], jobSpeed: Double, failedConfigIDs: Set<String>, tried: Set<String>,
        bookLanguage: String?
    ) -> [DownloadFailover.Candidate] {
        let failedKeys = Set(configs.filter { failedConfigIDs.contains($0.configID) }.map(\.keyFingerprint))
        return DownloadFailover.candidates(
            configs.map(failoverCandidate), jobSpeed: jobSpeed, failedKeys: failedKeys,
            tried: tried.union(failedConfigIDs), bookLanguage: bookLanguage)
    }

    static func failoverCandidate(_ config: VoiceCandidate) -> DownloadFailover.Candidate {
        DownloadFailover.Candidate(
            configID: config.configID, keyFingerprint: config.keyFingerprint, voiceName: config.voice.voice,
            displayName: config.displayName, isFixedSpeed: !config.voice.supportsSpeed,
            speedRange: config.voice.speedRange,
            isUsable: config.isUsable && config.state.map { !outStates.contains($0) } ?? config.isUsable)
    }

    // MARK: The ratios (design-3 §3.5), sampled from the start chapter

    /// TTS characters per UTF-16 unit of a chapter's STORED text (rules skip URLs and
    /// similar, so a little under 1; less where text replacements delete, decision 121);
    /// 1 for an empty chapter. Stored units, because the ratio is multiplied with the
    /// outline's chapter lengths and with the distances between a download's positions,
    /// which are all stored.
    static func ttsPerDisplayUnit(_ chapter: PreparedChapter) -> Double {
        let display = chapter.offsets.storedLength
        let tts = chapter.sentences.reduce(0) { $0 + $1.characterCount }
        guard display > 0, tts > 0 else { return 1 }
        return Double(tts) / Double(display)
    }

    /// Counted characters per TTS character, with no markup (`CloudVoiceConfig.countedText`):
    /// about 1 on either service, which count every character once (decision 98); Azure
    /// counts the escaped text, so `&` and `<` count more.
    static func countedRatio(_ chapter: PreparedChapter, voice: CloudVoiceConfig) -> Double {
        var tts = 0
        var counted = 0
        for sentence in chapter.sentences where !sentence.isSkipped {
            tts += sentence.characterCount
            counted += voice.countedText(sentence.ttsText)
        }
        guard tts > 0, counted > 0 else { return 1 }
        return Double(counted) / Double(tts)
    }

    /// The counted markup of one request of `synthesis`: its wrappers on an empty text
    /// (`<prosody rate>` is 31 at a speed other than 1x, express-as with a style, `<lang>`);
    /// 0 for an OpenAI-compatible server.
    static func markupPerRequest(_ synthesis: CloudVoiceConfig) -> Int {
        synthesis.countedPerRequest
    }

    /// The output format's bytes per second: 6,000 at 48 kbit/s, 12,000 at 96. An
    /// OpenAI-compatible server picks its own bit rate: Azure's default stands in.
    static func bytesPerSecond(_ synthesis: CloudVoiceConfig) -> Int {
        (synthesis.azure.flatMap { MP3StreamFormat(azureOutputFormat: $0.outputFormat) } ?? .azureDefault).bitRate / 8
    }

    // MARK: The exact end (design-3 §3.5)

    /// The sentences of `chapter` for the exact path, as listening reads them, at their
    /// places in the stored text (decision 121: a download's end is persisted).
    static func exactSentences(_ chapter: PreparedChapter, speaksTitles: Bool) -> [DownloadRange.Sentence] {
        chapter.sentences(speakingTitle: speaksTitles).map {
            DownloadRange.Sentence(utf16Range: $0.storedRange, ttsCharacters: $0.characterCount)
        }
    }

    /// The fast range moved to a sentence end of its end chapter (`DownloadRange.exactEnd`):
    /// the characters the walk put in that chapter, counted again on its prepared
    /// sentences. A range that reaches the end of the book is left as it is.
    static func exactRange(_ fast: DownloadRange, endChapter: PreparedChapter, book: DownloadBook) -> DownloadRange {
        guard !fast.reachesEndOfBook, endChapter.index == fast.end.chapterIndex else { return fast }
        let entry = fast.start.chapterIndex == endChapter.index
            ? fast.start.utf16Offset
            : (book.speaksChapterTitles ? 0 : titleUTF16Length(endChapter))
        let estimatedInChapter = Int((Double(max(fast.end.utf16Offset - entry, 0)) * book.ttsPerDisplayUnit).rounded(.up))
        let (endOffset, counted) = DownloadRange.exactEnd(
            sentences: exactSentences(endChapter, speaksTitles: book.speaksChapterTitles), entryOffset: entry,
            wantedInChapter: estimatedInChapter)
        var range = fast
        range.end = TextPosition(chapterIndex: endChapter.index, utf16Offset: max(endOffset, entry))
        range.ttsCharacters = max(fast.ttsCharacters - estimatedInChapter + counted, counted)
        return range
    }

    /// UTF-16 length of the chapter's spoken title sentences in the stored text (0 without
    /// a title): where a download that does not speak titles enters the chapter.
    static func titleUTF16Length(_ chapter: PreparedChapter) -> Int {
        guard !chapter.titleSentences.isEmpty, chapter.sentences.indices.contains(chapter.titleSentences.upperBound - 1)
        else { return 0 }
        return chapter.sentences[chapter.titleSentences.upperBound - 1].storedRange.upperBound
    }

    /// The text of `hold`'s range that `pieces` hold, and the range's own text, in UTF-16
    /// units of the chapters' lengths; a piece crossing an edge of the range counts inside
    /// it only.
    static func heldText(
        _ pieces: [PieceSummary], in hold: DownloadHold, chapterLengths: [Int: Int]
    ) -> (heldUnits: Int, rangeUnits: Int) {
        func clipped(_ chapterIndex: Int, _ range: Range<Int>) -> Int {
            let lower = chapterIndex == hold.start.chapterIndex ? max(range.lowerBound, hold.start.utf16Offset) : range.lowerBound
            let upper = chapterIndex == hold.end.chapterIndex ? min(range.upperBound, hold.end.utf16Offset) : range.upperBound
            return max(upper - lower, 0)
        }
        var rangeUnits = 0
        for (index, length) in chapterLengths where index >= hold.start.chapterIndex && index <= hold.end.chapterIndex {
            rangeUnits += clipped(index, 0..<max(length, 0))
        }
        var heldUnits = 0
        for piece in hold.held(in: pieces).pieces {
            heldUnits += clipped(piece.chapterIndex, piece.utf16Range)
        }
        return (heldUnits, rangeUnits)
    }
}

/// The range `startDownload` writes (the exact path), with what the row needs besides.
typealias DownloadStartRange = (range: DownloadRange, startTextHash: String?, endChapterTitle: String)

extension NovelHereServices {
    // MARK: - The plan

    /// Everything the Download sheet shows for `bookID` (design-3 §3, §9), read once when it
    /// opens; `downloadsAhead` (unfinished downloads before it) and `background` come from
    /// the runner.
    func makeDownloadPlan(bookID: String, downloadsAhead: Int, background: BackgroundAvailability) async -> DownloadPlanResult {
        let candidates = downloadVoiceCandidates()
        guard candidates.contains(where: \.isUsable) else { return .unavailable(.noCloudVoice) }
        guard hasCloudConsent else { return .unavailable(.noConsent) }
        guard let outline = try? await library.outline(bookID: bookID), !outline.chapters.isEmpty else {
            return .unavailable(.bookUnavailable)
        }
        let settings = pushedSettings ?? ListeningSettingsValues()
        let link = coordinator.snapshot.link
        guard let (chosen, mayBeOut) = DownloadPlanner.chooseVoice(candidates, activeConfigID: link.activeConfigID) else {
            return .unavailable(.noCloudVoice)
        }
        let voice = DownloadPlanner.frozenVoice(
            configID: chosen.configID, displayName: chosen.displayName, voice: chosen.voice,
            speedSetting: configSpeed(chosen.configID), mayBeOut: mayBeOut)
        // The chosen voice's own speed (requests-6 decision 49).
        let speed = DownloadPace.speed(
            setting: configSpeed(chosen.configID), isFixedSpeed: voice.isFixedSpeed, range: chosen.voice.speedRange)

        // The starts, each mapped to its sentence's first character.
        let first = outline.firstChapterToListen(skippingFrontMatter: settings.skipsFrontMatter) ?? outline.chapters[0].index
        var placed: [DownloadPlanner.Placed] = []
        var prepared: [Int: PreparedChapter] = [:]
        func chapter(_ index: Int) async -> PreparedChapter? {
            if let known = prepared[index] { return known }
            let loaded = try? await library.chapter(bookID: bookID, index: index, urgency: .background)
            prepared[index] = loaded
            return loaded
        }
        for kind in [PositionKind.listening, .reading] {
            guard let saved = try? await database.positions.position(bookID: bookID, kind: kind),
                  let resolved = try? await Self.resolve(saved, books: database.books),
                  let loaded = await chapter(resolved.chapterIndex) else { continue }
            placed.append(DownloadPlanner.Placed(
                kind: kind == .listening ? .listening : .reading,
                position: Self.sentenceStart(of: resolved, in: loaded), updatedAt: saved.updatedAt))
        }
        let beginning = DownloadPlanner.Placed(kind: .beginning, position: TextPosition(chapterIndex: first), updatedAt: nil)
        let choice = DownloadPlanner.starts(
            listening: placed.first { $0.kind == .listening }, reading: placed.first { $0.kind == .reading },
            beginning: beginning)

        // The ratios from the default start's chapter, and the pace.
        let defaultPlaced = choice.starts.first { $0.kind == choice.defaultKind } ?? beginning
        guard let sample = await chapter(defaultPlaced.position.chapterIndex) else { return .unavailable(.bookUnavailable) }
        let book = DownloadBook(
            chapters: outline.chapters.map { outlineChapter in
                DownloadBook.Chapter(
                    index: outlineChapter.index, utf16Length: outlineChapter.utf16Length,
                    titleUTF16Length: prepared[outlineChapter.index].map(DownloadPlanner.titleUTF16Length) ?? 0,
                    isFrontMatter: outlineChapter.isFrontMatter)
            },
            speaksChapterTitles: settings.speaksChapterTitles, skipsFrontMatter: settings.skipsFrontMatter,
            ttsPerDisplayUnit: DownloadPlanner.ttsPerDisplayUnit(sample))
        let script = DownloadPace.Script(bookLanguage: outline.metadata.language)
            ?? .detect(in: String(sample.text.prefix(2_000)))
        // The pace at the speed (design-2 §1.7, `UsageKey.pace`), as the 1× pace that
        // `DownloadPace` divides by the speed.
        let measured = await UsageKey.pace(of: chosen.voice.atSpeed(1).fingerprint, rate: speed, scheduler: scheduler)
            .map { $0 * speed }
        let pace = DownloadPace.choose(
            measuredSecondsPerCharacter: measured,
            measuredCharacters: measured == nil ? 0 : DownloadPace.minimumMeasuredCharacters, script: script, speed: speed)

        let starts = choice.starts.compactMap { placed -> DownloadPlan.Start? in
            let characters = book.charactersToEnd(from: placed.position)
            guard characters > 0 else { return nil }
            let title = outline.pdfNavigation.map { $0.entry(at: placed.position)?.title ?? "" }
                ?? outline.chapters.first { $0.index == placed.position.chapterIndex }?.title ?? ""
            return DownloadPlan.Start(
                kind: placed.kind, position: placed.position, chapterTitle: title, updatedAt: placed.updatedAt,
                restOfBookCharacters: characters, restOfBookSeconds: pace.listeningSeconds(forCharacters: characters))
        }
        guard let fallbackStart = starts.first else { return .unavailable(.nothingLeft) }
        let defaultStart = starts.contains { $0.kind == choice.defaultKind } ? choice.defaultKind : fallbackStart.kind

        let failover = DownloadPlanner.failoverCandidates(
            candidates, jobSpeed: speed, failedConfigIDs: [chosen.configID], tried: [chosen.configID],
            bookLanguage: outline.metadata.language)
        let titles = Dictionary(outline.chapters.map { ($0.index, $0.title) }, uniquingKeysWith: { first, _ in first })
        let freeBytes = await freeSpace()
        let used = await usedThisMonth(keyFingerprint: chosen.keyFingerprint)
        // Azure's figure times an Azure voice; another service's voice is timed by what its
        // own server took, and not at all before that was measured (owner question 20).
        let synthesisTime: DownloadEstimate.SynthesisTime
        if chosen.voice.azure != nil {
            synthesisTime = .azure
        } else if let measured = await scheduler.measuredSynthesisSecondsPerCharacter(configID: chosen.configID) {
            synthesisTime = .measured(secondsPerCharacter: measured)
        } else {
            synthesisTime = .unmeasured
        }
        return .ready(DownloadPlan(
            bookID: bookID, bookTitle: outline.metadata.title, starts: starts, defaultStart: defaultStart, voice: voice,
            failoverCandidates: failover, speed: speed, book: book, pace: pace,
            countedRatio: DownloadPlanner.countedRatio(sample, voice: voice.synthesis), markupPerRequest: DownloadPlanner.markupPerRequest(voice.synthesis),
            requestSize: chosen.requestSize, monthlyAllowance: chosen.hasMonthlyAllowance ? chosen.monthlyAllowance : nil,
            serviceEnforcesAllowance: chosen.voice.serviceEnforcesMonthlyAllowance, usedThisMonth: used,
            bytesPerSecond: DownloadPlanner.bytesPerSecond(voice.synthesis),
            background: background, downloadsAhead: max(downloadsAhead, 0),
            isOnDeviceVoiceChosen: link.outlook == .unavailable(.onDeviceVoiceChosen), playFirstOrder: settings.playFirstOrder,
            bookLanguage: outline.metadata.language, chapterTitles: titles, freeBytes: freeBytes,
            maxStartsPerMinute: RateLimiterConfiguration(requestsPerMinute: chosen.requestsPerMinute).downloadMaxStartsPerWindow,
            maxRequestsAtOnce: chosen.maxRequestsAtOnce, synthesisTime: synthesisTime))
    }

    // MARK: - The estimate and the range

    /// The estimate of `hours` (nil: the rest of the book) from `start` (design-3 §3.5): the
    /// fast path walks the outline; `exact` also prepares the end chapter (the end at a
    /// sentence end) and counts what the starting voice has stored in the range. Nil when
    /// nothing is left from that start or the hours are not valid.
    func makeDownloadEstimate(
        _ plan: DownloadPlan, start: DownloadPlan.Start.Kind, hours: Double?, exact: Bool, freeBytes: Int64?
    ) async -> DownloadPlanEstimate? {
        guard let chosen = plan.start(start) ?? plan.starts.first,
              var range = DownloadRange.walk(from: chosen.position, hours: hours, book: plan.book, pace: plan.pace)
        else { return nil }
        var holes = range.ttsCharacters
        var already: TimeInterval = 0
        if exact {
            if let endChapter = try? await library.chapter(bookID: plan.bookID, index: range.end.chapterIndex, urgency: .background) {
                range = DownloadPlanner.exactRange(range, endChapter: endChapter, book: plan.book)
            }
            let hold = DownloadHold(bookID: plan.bookID, fingerprints: [plan.voice.fingerprint], start: range.start, end: range.end)
            let pieces = (try? await audioStore.storedPieces(bookID: plan.bookID, fingerprints: [plan.voice.fingerprint])) ?? []
            let stored = hold.held(in: pieces)
            already = stored.seconds
            let storedCharacters = Int((Double(stored.displayUnits) * plan.book.ttsPerDisplayUnit).rounded())
            holes = max(range.ttsCharacters - storedCharacters, 0)
        }
        let figures = DownloadEstimate(DownloadEstimate.Inputs(
            requestedSeconds: hours.map { $0 * 3600 }, restOfBookCharacters: chosen.restOfBookCharacters,
            holeCharacters: holes, alreadyDownloadedSeconds: already, pace: plan.pace, countedRatio: plan.countedRatio,
            markupPerRequest: plan.markupPerRequest, requestSize: plan.requestSize, monthlyAllowance: plan.monthlyAllowance,
            serviceEnforcesAllowance: plan.serviceEnforcesAllowance, usedThisMonth: plan.usedThisMonth,
            bytesPerSecond: plan.bytesPerSecond, freeBytes: freeBytes,
            isAudioPlaying: coordinator.snapshot.state == .playing || coordinator.snapshot.state == .onDeviceVoice,
            maxStartsPerMinute: plan.maxStartsPerMinute, maxRequestsAtOnce: plan.maxRequestsAtOnce,
            hasUnfinishedDownload: plan.downloadsAhead > 0,
            startingVoiceMayBeOut: plan.voice.mayBeOutOfQuota ? plan.voice.displayName : nil,
            canFailOver: !plan.failoverCandidates.isEmpty, synthesisTime: plan.synthesisTime))
        return DownloadPlanEstimate(
            start: chosen.kind, hours: hours, range: range,
            endChapterTitle: await chapterTitle(range.end.chapterIndex, of: plan), figures: figures, isExact: exact)
    }

    /// The range `startDownload` writes: the exact path, ending at a sentence end. With
    /// `capCharacters` (DEBUG `-NHDownloadCapCharacters n`) it ends instead at the first
    /// sentence end at or after n TTS characters, when that comes first.
    func makeDownloadRange(
        _ plan: DownloadPlan, start: DownloadPlan.Start.Kind, hours: Double?, capCharacters: Int?
    ) async -> DownloadStartRange? {
        guard let chosen = plan.start(start) ?? plan.starts.first,
              var range = DownloadRange.walk(from: chosen.position, hours: hours, book: plan.book, pace: plan.pace)
        else { return nil }
        if let endChapter = try? await library.chapter(bookID: plan.bookID, index: range.end.chapterIndex, urgency: .background) {
            range = DownloadPlanner.exactRange(range, endChapter: endChapter, book: plan.book)
        }
        if let cap = capCharacters, cap < range.ttsCharacters,
           let capped = await walkExactly(bookID: plan.bookID, from: range.start, characters: cap, book: plan.book),
           capped.end < range.end {
            range = DownloadRange(start: range.start, end: capped.end, ttsCharacters: capped.characters, reachesEndOfBook: false)
        }
        guard range.start < range.end, range.ttsCharacters > 0 else { return nil }
        let hash = (try? await library.chapter(bookID: plan.bookID, index: range.start.chapterIndex, urgency: .background))?.textHash
        return (range, hash, await chapterTitle(range.end.chapterIndex, of: plan))
    }

    /// Top-up (design-3 §4.2): the end of `download` moved on by about `characters` TTS
    /// characters, walking from its end in listening order and ending at a sentence end.
    /// Nil when nothing is left after its end.
    func extendedDownloadEnd(
        _ download: StoredDownload, byCharacters characters: Int
    ) async -> (end: TextPosition, totalCharacters: Int)? {
        guard characters > 0, let outline = try? await library.outline(bookID: download.bookID) else { return nil }
        let book = DownloadBook(
            chapters: outline.chapters.map {
                DownloadBook.Chapter(index: $0.index, utf16Length: $0.utf16Length, isFrontMatter: $0.isFrontMatter)
            },
            speaksChapterTitles: download.speaksChapterTitles, skipsFrontMatter: download.skipsFrontMatter)
        guard let walked = await walkExactly(bookID: download.bookID, from: download.end, characters: characters, book: book),
              walked.end > download.end else { return nil }
        return (walked.end, download.totalCharacters + walked.characters)
    }

    /// From `start`, through prepared chapters in listening order, to the first sentence
    /// end at or after `characters` TTS characters (or the end of the book): the end and the
    /// characters counted. Prepares only the chapters it passes through.
    private func walkExactly(
        bookID: String, from start: TextPosition, characters wanted: Int, book: DownloadBook
    ) async -> (end: TextPosition, characters: Int)? {
        var index: Int? = start.chapterIndex
        var entry = start.utf16Offset
        var counted = 0
        var last: TextPosition?
        while let chapterIndex = index {
            guard let chapter = try? await library.chapter(bookID: bookID, index: chapterIndex, urgency: .background) else { return nil }
            let sentences = DownloadPlanner.exactSentences(chapter, speaksTitles: book.speaksChapterTitles)
            let (endOffset, inChapter) = DownloadRange.exactEnd(
                sentences: sentences, entryOffset: entry, wantedInChapter: wanted - counted)
            counted += inChapter
            if inChapter > 0 { last = TextPosition(chapterIndex: chapterIndex, utf16Offset: endOffset) }
            if counted >= wanted, let last { return (last, counted) }
            index = book.chapterToListen(after: chapterIndex)
            entry = 0
        }
        return last.map { ($0, counted) }
    }

    // MARK: - Failover (design-3 §6.5, §6.6)

    /// The voices a download of `bookID` may move to after `failedConfigIDs`, in the user's
    /// order.
    func downloadFailoverCandidates(
        bookID: String, jobSpeed: Double, failedConfigIDs: Set<String>, tried: Set<String>
    ) async -> [DownloadFailover.Candidate] {
        guard hasCloudConsent else { return [] }
        let language = (try? await library.outline(bookID: bookID))?.metadata.language
        return downloadFailoverCandidates(
            bookLanguage: language, jobSpeed: jobSpeed, failedConfigIDs: failedConfigIDs, tried: tried)
    }

    /// The same for a book whose language is known.
    func downloadFailoverCandidates(
        bookLanguage: String?, jobSpeed: Double, failedConfigIDs: Set<String>, tried: Set<String>
    ) -> [DownloadFailover.Candidate] {
        guard hasCloudConsent else { return [] }
        return DownloadPlanner.failoverCandidates(
            downloadVoiceCandidates(), jobSpeed: jobSpeed, failedConfigIDs: failedConfigIDs, tried: tried,
            bookLanguage: bookLanguage)
    }

    /// `configID`'s voice frozen at a download's `speed`; nil when the config is gone, off,
    /// has no key, is of a shape this build can't use, or can't make the speed (a Fixed
    /// Speed voice makes only 1x, an Azure voice 0.5x–2x).
    func frozenDownloadVoice(configID: String, speed: Double) async -> DownloadPlan.Voice? {
        guard let config = downloadVoiceCandidates().first(where: { $0.configID == configID }), config.isUsable else {
            return nil
        }
        if config.voice.supportsSpeed ? !config.voice.speedRange.contains(speed) : speed != 1 { return nil }
        return DownloadPlanner.frozenVoice(
            configID: config.configID, displayName: config.displayName, voice: config.voice, speedSetting: speed)
    }

    // MARK: - Reads

    /// Every stored config as a download candidate, in the user's order, with the
    /// scheduler's last state of each.
    func downloadVoiceCandidates() -> [DownloadPlanner.VoiceCandidate] {
        let link = coordinator.snapshot.link
        return storedConfigs.compactMap { stored -> DownloadPlanner.VoiceCandidate? in
            guard let voice = StoredConfigShape(stored).voice else { return nil }
            let state = link.configs.first { $0.configID == stored.id }?.state
            return DownloadPlanner.VoiceCandidate(
                configID: stored.id, displayName: stored.name, voice: voice, keyFingerprint: stored.keyFingerprint ?? "",
                tier: stored.tier, monthlyAllowance: stored.monthlyAllowance ?? ProviderLimitDefaults.monthlyAllowance,
                requestSize: SchedulerConfig(stored).requestSize,
                requestsPerMinute: stored.requestsPerMinute ?? ProviderLimitDefaults.requestsPerMinute,
                maxRequestsAtOnce: voice.maxRequestsAtOnce, state: state,
                isUsable: stored.isEnabled && stored.keyFingerprint != nil && state != .unusable && state != .missingKey)
        }
    }

    /// Counted characters used this period on a key: committed + lost + pending, in the
    /// period the usage meter counts (`UsageKey.resetDay`).
    func usedThisMonth(keyFingerprint: String) async -> Int {
        guard !keyFingerprint.isEmpty else { return 0 }
        let resetDay = UsageKey.resetDay(of: keyFingerprint, in: storedConfigs)
        let period = UsagePeriod.containing(environment.dates.now(), resetDay: resetDay)
        guard let totals = await UsageKey.totals(
            UsageRecordKey(keyFingerprint: keyFingerprint, period: period), usage: database.usage,
            diagnostics: database.diagnostics)
        else { return 0 }
        return totals.committed + totals.lost + totals.pending
    }

    /// The title of chapter `index`: from the plan (it holds every chapter's), the outline
    /// read only for a plan made without them.
    private func chapterTitle(_ index: Int, of plan: DownloadPlan) async -> String {
        if let title = plan.chapterTitles[index] { return title }
        if let title = plan.starts.first(where: { $0.position.chapterIndex == index })?.chapterTitle { return title }
        return (try? await library.outline(bookID: plan.bookID))?.chapters.first { $0.index == index }?.title ?? ""
    }

    /// The first character of the sentence that holds `position` (the chapter's start when
    /// it holds none). Both are positions in the stored text (decision 121): `position` is
    /// a saved listening or reading position, and the result is written as a download's start.
    nonisolated static func sentenceStart(of position: TextPosition, in chapter: PreparedChapter) -> TextPosition {
        guard let index = chapter.sentenceIndex(containingStored: position.utf16Offset),
              let offset = chapter.storedOffset(ofSentence: index)
        else { return TextPosition(chapterIndex: chapter.index) }
        return TextPosition(chapterIndex: chapter.index, utf16Offset: offset)
    }
}
