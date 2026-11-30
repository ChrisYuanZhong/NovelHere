#if DEBUG
    import CoreModel
    import Foundation
    import Listening
    import ListeningShared
    import OSLog
    import TTSPlanning

    /// The Downloads UI's launch arguments (design-3 §9 "Debug automation"; plan 8.3). Debug
    /// builds only. Read straight from `UserDefaults` (launch arguments land there):
    ///
    /// | Argument | Effect |
    /// |---|---|
    /// | `-HBDownloadStates 1` | The Downloads list, 听书's Downloads section, the library rings, the book's Details row and Settings → Storage show fake downloads of the newest book in every state and wait; nothing is stored or sent, and their actions only change the fakes. With `-HBFakeContinuedTask 0` as well, background time counts as unavailable (Keep Downloading in Background hides). |
    /// | `-HBFakeProvisioningExpiry <days>` | The signing line shows as if the build's profile expired that many days from now (2 shows the warning). |
    enum DownloadsDebug {
        static let logger = Logger(subsystem: "com.chrisyuanzhong.HereBook", category: "DebugDownloads")

        /// `-HBDownloadStates 1`.
        static var showsStates: Bool {
            UserDefaults.standard.bool(forKey: "HBDownloadStates")
        }

        /// `-HBFakeContinuedTask 0` given explicitly: with the fakes, background time counts as
        /// unavailable (Keep Downloading in Background hides; "Keeps going while HereBook is
        /// open." shows), as in the Simulator. Without it the button shows (RQ-P2).
        static var backgroundTaskUnavailable: Bool {
            let defaults = UserDefaults.standard
            return defaults.object(forKey: "HBFakeContinuedTask") != nil && !defaults.bool(forKey: "HBFakeContinuedTask")
        }

        /// `-HBFakeProvisioningExpiry <days>`: the profile's end that many days from now.
        static var fakeProvisioningExpiry: Date? {
            guard let raw = UserDefaults.standard.string(forKey: "HBFakeProvisioningExpiry") else { return nil }
            guard let days = Double(raw), days.isFinite else {
                logger.error("-HBFakeProvisioningExpiry wants a number of days; ignored")
                return nil
            }
            return Date.now.addingTimeInterval(days * 86_400)
        }

        // MARK: - Fake records

        /// One record of every state and wait (design-3 §4.3, §6.6), all of `bookID`.
        static func fakeRecords(bookID: String = "debug.book", title: String = "Sample Book") -> [DownloadRecord] {
            let now = Date.now
            let xiaoxiao = voice("c1", "Xiaoxiao", "zh-CN-XiaoxiaoNeural", from: 0, reason: .start, seconds: 9 * 3600)
            let yunxi = voice("c2", "Yunxi", "zh-CN-YunxiNeural", from: 40, reason: .quota, seconds: 2 * 3600)
            var order = 0
            func make(
                _ state: DownloadState, activity: DownloadMachine.Activity? = nil, pause: DownloadPauseReason? = nil,
                detail: DownloadWait? = nil, done: Double, voices: [DownloadRecord.Voice]? = nil, speed: Double = 1.2,
                holes: DownloadRecord.Holes? = nil, matches: Bool = true, note: DownloadRecord.PlaybackNote? = nil,
                onDevice: Bool = false, continueWith: DownloadFailover.Candidate? = nil, offersKeep: Bool = false,
                requested: TimeInterval? = 15 * 3600, age: TimeInterval = 3600
            ) -> DownloadRecord {
                order += 1
                let total = 270_000
                let doneCharacters = Int(Double(total) * done)
                let seconds = (requested ?? 37 * 3600 + 20 * 60) * done
                return DownloadRecord(
                    id: DownloadID(rawValue: "debug-\(order)"), bookID: bookID, bookTitle: title, state: state,
                    pauseReason: pause, pauseDetail: detail, activity: activity, sortOrder: order,
                    requestedSeconds: requested, speed: speed, allowsCellular: order.isMultiple(of: 2),
                    start: TextPosition(chapterIndex: 11), end: TextPosition(chapterIndex: 62),
                    startChapterTitle: "第十二章", endChapterTitle: "第六十三章", voices: voices ?? [xiaoxiao],
                    totalCharacters: total, doneCharacters: doneCharacters, countedCharacters: doneCharacters * 2,
                    listeningSeconds: seconds, byteCount: Int64(seconds * 6_000), holes: holes,
                    usesOnDeviceVoiceForSome: onDevice, matchesCurrentSettings: matches,
                    createdAt: now.addingTimeInterval(-age), finishedAt: state == .finished ? now.addingTimeInterval(-age / 2) : nil,
                    taskState: .none, offersKeepDownloadingInBackground: offersKeep, continueCandidate: continueWith,
                    playbackNote: matches ? nil : note)
            }
            let candidate = DownloadFailover.Candidate(
                configID: "c2", keyFingerprint: "k2", voiceName: "zh-CN-YunxiNeural", displayName: "Yunxi")
            var records: [DownloadRecord] = [
                make(.active, activity: .running, done: 0.21, voices: [xiaoxiao, yunxi], offersKeep: true),
                make(.active, activity: .queued, done: 0),
            ]
            for wait in DownloadWait.allCases {
                records.append(
                    make(
                        .active, activity: .waiting(wait), done: 0.34,
                        continueWith: wait == .voiceRemoved ? candidate : nil))
            }
            records += [
                make(.paused, pause: .user, done: 0.5),
                make(.paused, pause: .appClosed, done: 0.12),
                make(.paused, pause: .stoppedInBackground, detail: .offline, done: 0.66),
                make(.paused, pause: .stoppedInBackground, done: 0.4),
                make(.paused, pause: .storage, done: 0.8),
                make(.paused, pause: .failed, done: 0.05),
                make(.finished, done: 1, voices: [xiaoxiao, yunxi], age: 86_400),
                make(.finished, done: 1, speed: 1, matches: false, note: .whenSettingsMatchOrCloudCannotPlay, age: 2 * 86_400),
                make(.finished, done: 1, matches: false, note: .playsFirst, age: 3 * 86_400),
                make(.finished, done: 0.9, holes: .changed, age: 4 * 86_400),
                make(.finished, done: 0.6, holes: .missing, onDevice: true, requested: nil, age: 5 * 86_400),
                make(.finished, done: 1, voices: [xiaoxiao], speed: 1, requested: 3600, age: 6 * 86_400),
            ]
            return records
        }

        /// The Storage figures of the fakes.
        static func fakeStorage(_ records: [DownloadRecord]) -> StorageSummary {
            let bytes = records.reduce(Int64(0)) { $0 + $1.byteCount }
            return StorageSummary(
                downloads: StoredAudioTotal(pieceCount: records.count * 100, byteCount: bytes, seconds: 0),
                kept: StoredAudioTotal(pieceCount: 40, byteCount: 300_000_000, seconds: 50_000),
                other: StoredAudioTotal(pieceCount: 12, byteCount: 24_000_000, seconds: 4_000),
                downloadCount: records.count, freeBytes: 41_200_000_000)
        }

        /// What an action does to the fakes: nothing is sent.
        static func acted(on id: DownloadID, in records: [DownloadRecord]) -> [DownloadRecord] {
            guard let index = records.firstIndex(where: { $0.id == id }) else { return records }
            var changed = records
            var record = changed[index]
            switch (record.state, record.activity) {
            case (.active, _):
                record.state = .paused
                record.pauseReason = .user
                record.activity = nil
            case (.paused, _):
                record.state = .active
                record.pauseReason = nil
                record.activity = .running
            case (.finished, _):
                changed.remove(at: index)
                logger.info("Fake download removed")
                return changed
            }
            changed[index] = record
            return changed
        }

        /// A fake record's bar: its done share from a fifth into the book, in two parts when
        /// it has holes, the listening position a little in.
        static func fakeBar(_ record: DownloadRecord) -> DownloadBar {
            let span = 0.6 * record.doneFraction
            var segments = [DownloadBar.Segment(lower: 0.2, upper: 0.2 + max(span, 0.005))]
            if record.holes != nil, span > 0.1 {
                segments = [
                    DownloadBar.Segment(lower: 0.2, upper: 0.2 + span * 0.4),
                    DownloadBar.Segment(lower: 0.2 + span * 0.55, upper: 0.2 + span),
                ]
            }
            return DownloadBar(segments: segments, position: 0.3, firstChapter: 11, lastChapter: 62)
        }

        /// Cancel on a fake: kept, it finishes with missing parts; deleted, it goes.
        static func canceled(_ id: DownloadID, keepingAudio: Bool, in records: [DownloadRecord]) -> [DownloadRecord] {
            guard keepingAudio else { return records.filter { $0.id != id } }
            return records.map { record in
                guard record.id == id else { return record }
                var kept = record
                kept.state = .finished
                kept.activity = nil
                kept.pauseReason = nil
                kept.finishedAt = .now
                kept.holes = .missing
                return kept
            }
        }

        private static func voice(
            _ configID: String, _ name: String, _ voice: String, from chapter: Int, reason: DownloadVoiceReason,
            seconds: TimeInterval
        ) -> DownloadRecord.Voice {
            DownloadRecord.Voice(
                configID: configID, displayName: name,
                fingerprint: VoiceFingerprint(
                    serviceFamily: "azure", voice: voice, outputFormat: "audio-24khz-48kbitrate-mono-mp3", serverRate: "1.2"),
                from: TextPosition(chapterIndex: chapter), reason: reason, listeningSeconds: seconds,
                isEditedSince: reason == .start)
        }
    }
#endif
