import CoreModel
import Foundation
import Listening
import ListeningCoordinator
import ListeningShared
import TTSControl
import TTSPlanning

/// The Downloads UI's words (design-3 §10, worded for Play First's order, decision 51), in
/// the app's language. Durations and sizes come from the system's formatters; VoiceOver gets
/// the wide units ("15 hours", "15小时"), never "h". Every function takes a `locale` so the
/// tests can read both languages; the app passes none.
enum DownloadText {
    // MARK: - Numbers

    /// "3 hr, 10 min" (abbreviated) or "3 hours, 10 minutes" (wide); under a minute counts
    /// as "0 min".
    nonisolated static func duration(_ seconds: TimeInterval, wide: Bool = false, locale: Locale = .current) -> String {
        let clamped = max(seconds.isFinite ? seconds : 0, 0)
        let minutes = (clamped / 60).rounded()
        let width: Duration.UnitsFormatStyle.UnitWidth = wide ? .wide : .abbreviated
        guard minutes >= 1 else {
            return Duration.seconds(0).formatted(.units(allowed: [.minutes], width: width).locale(locale))
        }
        return Duration.seconds(minutes * 60).formatted(
            .units(allowed: [.hours, .minutes], width: width, zeroValueUnits: .hide).locale(locale))
    }

    /// The size as every screen shows it (`ByteCountText`: "0 KB", never "Zero KB"). Sizes
    /// read alike in both languages, so the locale changes nothing.
    nonisolated static func bytes(_ count: Int64, locale: Locale = .current) -> String {
        ByteCountText.string(count)
    }

    static func count(_ value: Int, locale: Locale = .current) -> String {
        value.formatted(.number.locale(locale))
    }

    static func percent(_ share: Double, locale: Locale = .current) -> String {
        let value = share.isFinite ? share : 0
        return value.formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }

    /// "≈ 270,000" / "约 270,000".
    static func approximately(_ value: String, locale: Locale = .current) -> String {
        string("≈ \(value)", locale, "An estimate in the Download sheet: about this much (design-3 §3.5).")
    }

    /// Hours as the slider and the field show them: whole or one decimal ("1.5").
    static func hoursNumber(_ hours: Double, locale: Locale = .current) -> String {
        hours.formatted(.number.precision(.fractionLength(0...1)).grouping(.never).locale(locale))
    }

    // MARK: - The sheet (design-3 §3)

    /// "Rest of the book: 37 hr, 20 min."
    static func restOfBook(_ seconds: TimeInterval, locale: Locale = .current) -> String {
        let time = duration(seconds, locale: locale)
        return string("Rest of the book: \(time).", locale, "Download sheet: listening time from the start to the end of the book (design-3 §3.2).")
    }

    /// The big label's "Rest of Book" and the button.
    static func restOfBookLabel(locale: Locale = .current) -> String {
        string("Rest of Book", locale, "Download sheet: the button that sets the time to the rest of the book, and the big label when the time asked for reaches the book's end (design-3 §3.2).")
    }

    static func stopsAtEnd(locale: Locale = .current) -> String {
        string("The download stops at the end of the book.", locale, "Download sheet: footer when the hours asked for are more than the book has left (design-3 §3.2).")
    }

    static func enterHours(locale: Locale = .current) -> String {
        string("Enter a number of hours.", locale, "Download sheet: footer while the typed hours are zero, negative or not a number; Download is disabled (design-3 §3.2).")
    }

    /// The row that says where the download starts.
    static func startKind(_ kind: DownloadPlan.Start.Kind, locale: Locale = .current) -> String {
        switch kind {
        case .listening:
            string("From where you're listening", locale, "Download sheet, Starts At: the download starts at the listening position (design-3 §3.3).")
        case .reading:
            string("From where you're reading", locale, "Download sheet, Starts At: the download starts at the reading position (design-3 §3.3).")
        case .beginning:
            string("From the beginning", locale, "Download sheet, Starts At: the book has no position; the download starts at its first chapter (design-3 §3.3).")
        }
    }

    /// The Starts At menu's choices when both positions exist and differ.
    static func startChoice(_ kind: DownloadPlan.Start.Kind, locale: Locale = .current) -> String {
        switch kind {
        case .listening:
            string("Where you're listening", locale, "Download sheet, the Starts At menu: start at the listening position (design-3 §3.3).")
        case .reading:
            string("Where you're reading", locale, "Download sheet, the Starts At menu: start at the reading position (design-3 §3.3).")
        case .beginning:
            startKind(.beginning, locale: locale)
        }
    }

    /// "Xiaoxiao · 1.2×", or the Fixed Speed wording.
    static func voiceAndSpeed(name: String, speed: Double, isFixedSpeed: Bool, locale: Locale = .current) -> String {
        if isFixedSpeed {
            let fixed = string("1× (this voice has a fixed speed)", locale, "Download sheet, Voice row: a Fixed Speed voice (MAI, Dragon) is made at 1× whatever the speed setting (design-3 §3.4).")
            return name + " · " + fixed
        }
        return name + " · " + PlayerFormat.rate(speed, locale: locale)
    }

    /// The footer under Starts At, Ends Near and Voice (design-3 §3.4, worded for Play First:
    /// `downloadsFirst` when Downloads ranks above Current, requests-6 decision 51).
    static func voiceFooter(
        downloadsFirst: Bool, isOnDeviceVoiceChosen: Bool, voiceName: String, locale: Locale = .current
    ) -> String {
        var lines = [
            string("Made with the voice and speed you use now. Changing them later doesn't delete the download.", locale, "Download sheet: footer under the Voice row (design-3 §3.4)."),
        ]
        switch downloadsFirst {
        case false:
            lines.append(string("It plays with this voice and speed, and whenever the server voice can't play.", locale, "Download sheet: added to the Voice footer when Play First ranks Current above Downloads (decision 51)."))
            if isOnDeviceVoiceChosen {
                lines.append(string("You're using the on-device voice; this download plays when you switch to \(voiceName).", locale, "Download sheet: added to the Voice footer when the listener chose the on-device voice and Play First ranks Current above Downloads; the cloud voice's name (design-3 §3.4)."))
            }
        case true:
            lines.append(string("It plays first, whatever voice and speed you use.", locale, "Download sheet: added to the Voice footer when Play First ranks Downloads above Current (decision 51)."))
        }
        return sentences(lines)
    }

    /// The Estimate footer's warnings (design-3 §3.5), plain sentences shown with an icon.
    static func warning(_ warning: DownloadEstimate.Warning, locale: Locale = .current) -> String {
        switch warning {
        case .largeShare(let share):
            let percent = percent(share, locale: locale)
            return string("This download uses about \(percent) of the monthly allowance.", locale, "Download sheet warning: the download's share of the key's monthly allowance, 50% or more (design-3 §3.5).")
        case .moreThanLeftThisMonth(let canFailOver):
            return canFailOver
                ? string("That's more than this month has left. When it runs out, the download goes on with the next voice in your list, or waits for next month.", locale, "Download sheet warning: more characters than the monthly allowance has left (\"it\" is the allowance), and another voice can take over (design-3 §3.5).")
                : string("That's more than this month has left. When it runs out, the download waits for next month.", locale, "Download sheet warning: more characters than the monthly allowance has left (\"it\" is the allowance), and no other voice can take over (design-3 §3.5).")
        case .moreThanLeftThisMonthNotEnforced:
            // An OpenAI-compatible voice's allowance is only counted (PLAN 6.6): what stops a
            // download is the service's own refusal, as the Server Guide says.
            return string("That's more than this month has left. NovelHere doesn't stop the download when it runs out; the service's own limits apply.", locale, "Download sheet warning: more characters than the monthly allowance has left (\"it\" is the allowance) on an OpenAI-compatible voice, whose allowance NovelHere only counts: nothing stops at it, and the service's own limits apply (decision 124).")
        case .lowSpace:
            return string("There may not be enough free space. The download pauses if the iPhone runs low on storage.", locale, "Download sheet warning: the download is larger than the free space less 500 MB (design-3 §3.5).")
        case .slowRequestSize:
            return string("Downloads finish sooner with a larger request size for this voice.", locale, "Download sheet warning: a long download with a request size under 700 characters; the voice editor has the setting (design-3 §3.5).")
        case .queued:
            return startsAfterOthers(locale: locale)
        case .startingVoiceMayBeOut(let voice):
            return string("\(voice) may be out of quota. The download waits, or moves to the next voice.", locale, "Download sheet warning: every voice is in a quota, key or config state, so this one was taken anyway; the voice's name (design-3 §3.4).")
        }
    }

    static func startsAfterOthers(locale: Locale = .current) -> String {
        string("Starts after the downloads before it finish.", locale, "Download sheet: other downloads are unfinished, so this one waits in the queue (design-3 §3.5).")
    }

    /// The Estimate's "Characters" row, on every voice (decision 102): the characters the
    /// voice's service counts. Its own key: the catalog's "Characters" is the skip unit 字.
    static let charactersLabel = LocalizedStringResource(
        "Download Estimate: Characters", defaultValue: "Characters",
        comment: "Download sheet, Estimate: the characters the voice's service counts for the download, on every voice. Its own key because the catalog's “Characters” is the skip unit 字; the English value is “Characters”.")

    /// "≈ 540,000 of 500,000 · 80,000 used this month".
    static func allowanceDetail(counted: Int, allowance: Int, used: Int, locale: Locale = .current) -> String {
        let counted = count(counted, locale: locale)
        let allowance = count(allowance, locale: locale)
        let used = count(used, locale: locale)
        return string("≈ \(counted) of \(allowance) · \(used) used this month", locale, "Download sheet, under Monthly Allowance: counted characters of the download, the key's monthly allowance, and what is used this month (design-3 §3.5).")
    }

    /// The figure with "(estimated)" when the pace is the unmeasured seed of a non-CJK book.
    static func estimated(_ value: String, isEstimated: Bool, locale: Locale = .current) -> String {
        guard isEstimated else { return value }
        return string("\(value) (estimated)", locale, "Download sheet: a figure from the pace guessed for a non-Chinese book, not measured (design-3 §3.5).")
    }

    /// One line of the "While You're Away" footer (design-3 §3.5).
    static func backgroundLine(_ line: DownloadPlan.BackgroundLine, locale: Locale = .current) -> String {
        switch line {
        case .refreshOff:
            string("Background App Refresh is off for NovelHere, so the download keeps going only while NovelHere is open.", locale, "Download sheet, While You're Away: Background App Refresh is off or restricted (design-3 §3.5).")
        case .keepsGoingWhileOpen:
            keepsGoingWhileOpen(locale: locale)
        case .lowPowerMode:
            string("Low Power Mode is on, so the download may pause when you leave NovelHere.", locale, "Download sheet, While You're Away: Low Power Mode is on (design-3 §3.5).")
        case .lowDataMode:
            string("Low Data Mode is on, so the download may pause when you leave NovelHere.", locale, "Download sheet, While You're Away: the current network is in Low Data Mode (design-3 §3.5).")
        }
    }

    static func keepsGoingWhileOpen(locale: Locale = .current) -> String {
        string("Keeps going while NovelHere is open.", locale, "Downloads: background time is unavailable (the Simulator), or a download runs with no background task (continued on open, or its task ended; decision 115), so it runs only while NovelHere is open (design-3 §3.5, §8.2).")
    }

    // MARK: - States (design-3 §4.3, §6.6)

    /// The state line of a download: what it does now, or when it was made.
    static func stateLine(_ record: DownloadRecord, spoken: Bool = false, locale: Locale = .current) -> String {
        switch record.state {
        case .active:
            switch record.activity {
            case .running, nil:
                return downloadingLine(record, spoken: spoken, locale: locale)
            case .queued:
                return string("Waiting for another download", locale, "A download's state: another download runs first (design-3 §6.6).")
            case .waiting(let wait):
                return waitLine(wait, voiceName: record.voices.last?.displayName ?? "", locale: locale)
            }
        case .paused:
            return pausedLine(record.pauseReason, detail: record.pauseDetail, locale: locale)
        case .finished:
            return finishedLine(record, locale: locale)
        }
    }

    /// "Downloading · 3 hr, 10 min of 15 hr".
    static func downloadingLine(_ record: DownloadRecord, spoken: Bool = false, locale: Locale = .current) -> String {
        let downloading = string("Downloading", locale, "A download's state while it runs; followed by \" · \" and how much of it is done (design-3 §6.6).")
        guard let progress = progress(record, spoken: spoken, locale: locale) else { return downloading }
        if spoken { return downloading + ", " + progress }
        return downloading + " · " + progress
    }

    /// "3 hr, 10 min of 15 hr"; nil while the whole is unknown (the rest of the book with
    /// nothing done yet).
    static func progress(_ record: DownloadRecord, spoken: Bool = false, locale: Locale = .current) -> String? {
        guard let total = totalSeconds(record) else { return nil }
        let done = duration(record.listeningSeconds, wide: spoken, locale: locale)
        let whole = duration(total, wide: spoken, locale: locale)
        return string("\(done) of \(whole)", locale, "A download's progress: listening time downloaded of its whole listening time (design-3 §6.6).")
    }

    /// The download's whole listening time: as asked for, else (the rest of the book)
    /// extrapolated from what is done.
    static func totalSeconds(_ record: DownloadRecord) -> TimeInterval? {
        if let requested = record.requestedSeconds, requested > 0 { return requested }
        let fraction = record.doneFraction
        guard fraction >= 0.01, record.listeningSeconds > 0 else { return nil }
        return record.listeningSeconds / fraction
    }

    /// Why a running download sends nothing now (design-3 §6.6).
    static func waitLine(_ wait: DownloadWait, voiceName: String, locale: Locale = .current) -> String {
        switch wait {
        case .offline:
            string("Waiting for internet", locale, "A download's state: no network, or a failed check (design-3 §6.6).")
        case .wifi:
            string("Waiting for Wi-Fi", locale, "A download's state, and the background task card's short reason: the network is cellular and the download may not use it (design-3 §6.6).")
        case .cellularDenied:
            string("Cellular data is off for NovelHere in Settings.", locale, "A download's state: iOS says cellular data is off for NovelHere (design-3 §6.6).")
        case .unreliable:
            string("The connection is unreliable. Trying again soon.", locale, "A download's state: server trouble or lost requests; it waits before trying again (design-3 §6.6).")
        case .rateLimited:
            string("The service is busy. Trying again soon.", locale, "A download's state: the service answered with too many requests (429); it waits (design-3 §6.6).")
        case .listeningFirst:
            string("Waiting: listening comes first.", locale, "A download's state: playback needs the connection, which is not healthy (design-3 §6.6).")
        case .quota:
            string("The quota may be used up. Trying again later.", locale, "A download's state: its voices are out of quota and no other voice can take over (design-3 §6.6).")
        case .rejected:
            string("\(voiceName)'s key or settings were rejected.", locale, "A download's state: the voice's key or settings (an Azure region, a server's model or voice) were rejected and no other voice can take over; the voice's name (design-3 §6.6).")
        case .voiceRemoved:
            string("\(voiceName) was removed or turned off.", locale, "A download's state: its voice's configuration was deleted or turned off; the voice's name (design-3 §6.6).")
        case .consentWithdrawn:
            string("Server voices are off.", locale, "A download's state: cloud consent was withdrawn (design-3 §6.6).")
        case .locked:
            string("Waiting for the iPhone to be unlocked", locale, "A download's state: the key can't be read before the iPhone is first unlocked (design-3 §6.6).")
        case .storage:
            string("Not enough storage", locale, "Short reason a download paused, the background task card's subtitle (design-3 §5.4, §6.6).")
        case .satellite:
            string("Waiting for a better connection", locale, "A download's state: only a satellite connection; nothing is sent on it (design-3 §6.6).")
        case .replacements:
            // The reader's and the players' words for the same wait (decision 121).
            string("Applying replacements…", locale, "Reader, players and a download's state: shown while a chapter waits for the book's replacements for more than about a second (rules have no time limit).")
        }
    }

    /// The short reasons of a background stop (design-3 §6.6), the same words as the
    /// background task card's subtitle.
    nonisolated static func shortReason(_ reason: DownloadShortReason, locale: Locale = .current) -> String {
        switch reason {
        case .noInternet: string("No internet", locale, "Short reason a download paused, on the background task card (design-3 §6.6).")
        case .waitingForWiFi: string("Waiting for Wi-Fi", locale, "A download's state, and the background task card's short reason: the network is cellular and the download may not use it (design-3 §6.6).")
        case .serviceBusy: string("Service busy", locale, "Short reason a download paused, on the background task card (design-3 §6.6).")
        case .connectionUnreliable: string("Connection unreliable", locale, "Short reason a download paused, on the background task card (design-3 §6.6).")
        case .quotaUsedUp: string("Quota used up", locale, "Short reason a download paused, on the background task card (design-3 §6.6).")
        case .notEnoughStorage: string("Not enough storage", locale, "Short reason a download paused, on the background task card (design-3 §6.6).")
        case .weakConnection: string("Weak connection", locale, "Short reason a download paused, on the background task card: a satellite-only path (design-3 §6.6).")
        case .voiceUnavailable: string("Voice unavailable", locale, "Short reason a download paused, on the background task card: its voice was rejected, removed or turned off, or cloud voices are off.")
        case .waitingForUnlock: string("Waiting for unlock", locale, "Short reason a download paused, on the background task card: the key can't be read before the iPhone is first unlocked.")
        case .applyingReplacements: string("Applying replacements", locale, "Short reason a download paused, on the background task card: its next chapter was still waiting for the book's replacements (rules have no time limit).")
        }
    }

    /// A paused download (design-3 §4.3).
    static func pausedLine(_ reason: DownloadPauseReason?, detail: DownloadWait?, locale: Locale = .current) -> String {
        let continues = string("Continues when NovelHere opens", locale, "Added after \" · \" to a download paused because NovelHere was closed or stopped in the background (design-3 §4.3).")
        switch reason {
        case .user, nil:
            return string("Paused", locale, "A download's state: paused by the person (design-3 §4.3).")
        case .appClosed:
            return string("Paused: NovelHere was closed", locale, "A download's state: NovelHere was closed or killed while it ran (design-3 §4.3).") + " · " + continues
        case .stoppedInBackground:
            guard let detail else {
                return string("Paused in the background", locale, "A download's state: iOS stopped it in the background (design-3 §4.3).") + " · " + continues
            }
            let reason = shortReason(detail.shortReason, locale: locale)
            return string("Paused in the background: \(reason)", locale, "A download's state: iOS stopped it in the background, with the short reason, such as \"No internet\" (design-3 §4.3).") + " · " + continues
        case .storage:
            return string("Paused: not enough storage to save progress", locale, "A download's state: its progress could not be saved for a full disk; Resume after making room (design-3 §4.3).")
        case .failed:
            return string("Paused: couldn't save progress", locale, "A download's state: its progress could not be saved; Resume to try again (design-3 §4.3).")
        }
    }

    /// "Downloaded Nov 29", or why some parts are missing (design-3 §4.5).
    static func finishedLine(_ record: DownloadRecord, locale: Locale = .current) -> String {
        switch record.holes {
        case .changed:
            return string("Some parts changed. Download them again to listen offline.", locale, "A finished download whose text changed (replacement rules or a re-import); Download Missing Parts buys them (design-3 §4.5).")
        case .missing:
            return string("Some parts are missing.", locale, "A finished download kept on cancel before its end, with parts not downloaded (design-3 §4.5).")
        case nil:
            let date = (record.finishedAt ?? record.createdAt).formatted(.dateTime.month(.abbreviated).day().locale(locale))
            return string("Downloaded \(date)", locale, "A finished download's line: the day it finished (design-3 §8.3).")
        }
    }

    /// While running after a failover: "Moved on to Yunxi: Xiaoxiao's quota ran out."
    /// (design-3 §6.6); nil otherwise.
    static func movedOnLine(_ record: DownloadRecord, locale: Locale = .current) -> String? {
        guard record.state == .active, record.voices.count > 1, let current = record.voices.last else { return nil }
        let previous = record.voices[record.voices.count - 2].displayName
        switch current.reason {
        case .quota:
            return string("Moved on to \(current.displayName): \(previous)'s quota ran out.", locale, "A download's second line after it moved to the next voice when the previous one's quota ran out; the new voice, then the previous one (design-3 §6.6).")
        case .busy:
            return string("Moved on to \(current.displayName): \(previous) was busy.", locale, "A download's second line after it moved to a voice with another key because the previous one was busy in the background; the new voice, then the previous one (design-3 §6.6).")
        case .start, .rejected, .manual:
            return nil
        }
    }

    /// "Xiaoxiao + Yunxi · 1.2× · 15 hr · 324 MB"; for VoiceOver (`spoken`) with the wide
    /// duration and the speed in words, comma-separated.
    static func summaryLine(_ record: DownloadRecord, spoken: Bool = false, locale: Locale = .current) -> String {
        let names = record.voices.map(\.displayName).joined(separator: " + ")
        let rate = spoken
            ? PlayerFormat.spokenSpeed(record.speed, locale: locale) : PlayerFormat.rate(record.speed, locale: locale)
        // Nothing stored yet: no "0 min · Zero KB".
        let stored = record.byteCount > 0 || record.listeningSeconds > 0
        let length = stored ? duration(record.listeningSeconds, wide: spoken, locale: locale) : ""
        let size = stored ? bytes(record.byteCount, locale: locale) : ""
        return [names, rate, length, size]
            .filter { !$0.isEmpty }
            .joined(separator: spoken ? ", " : " · ")
    }

    /// The record's one-line note by Play First's order (design-3 §7.3, decision 51), shown
    /// only when its voice or speed differs from the current ones.
    static func note(_ record: DownloadRecord, locale: Locale = .current) -> String? {
        guard let note = record.playbackNote, let first = record.voices.first else { return nil }
        let speed = PlayerFormat.rate(record.speed, locale: locale)
        // The language's own list ("Yunxi, Xiaochen"; "Yunxi和Xiaochen"), not an English comma.
        let others = record.voices.dropFirst().map(\.displayName).formatted(.list(type: .and, width: .narrow).locale(locale))
        let made: String
        if others.isEmpty {
            made = string("Made with \(first.displayName) at \(speed).", locale, "A download's note: its voice and speed; followed by when it plays (design-3 §7.3).")
        } else if record.voices.dropFirst().contains(where: { $0.reason == .quota }) {
            made = string("Made with \(first.displayName) at \(speed) (\(others) after the quota ran out).", locale, "A download's note: its starting voice and speed, and the voices it moved to when the quota ran out; followed by when it plays (design-3 §7.3).")
        } else {
            made = string("Made with \(first.displayName) at \(speed) (then \(others)).", locale, "A download's note: its starting voice and speed, and the voices it moved to for another reason (busy, key rejected, the voice removed); followed by when it plays.")
        }
        return sentences([made, playbackNote(note, locale: locale)])
    }

    /// When a download plays, by Play First's order (decision 51).
    static func playbackNote(_ note: DownloadRecord.PlaybackNote, locale: Locale = .current) -> String {
        switch note {
        case .whenSettingsMatchOrCloudCannotPlay:
            string("Plays when your voice and speed match, and whenever the server voice can't play.", locale, "A download's note when Play First ranks Current above Downloads: when its audio plays (decision 51).")
        case .playsFirst:
            string("Plays first, whatever voice and speed you use.", locale, "A download's note when Play First ranks Downloads above Current: its audio plays first (decision 51).")
        }
    }

    /// "after Xiaoxiao's quota ran out" and the like, under a failover voice in the
    /// detail; the previous voice's name.
    static func voiceReason(_ reason: DownloadVoiceReason, previous: String, locale: Locale = .current) -> String? {
        switch reason {
        case .start:
            nil
        case .quota:
            string("after \(previous)'s quota ran out", locale, "Download detail, a voice the download moved to: why; the previous voice's name (design-3 §10).")
        case .rejected:
            string("after \(previous)'s key or settings were rejected", locale, "Download detail, a voice the download moved to: why; the previous voice's name (design-3 §10).")
        case .busy:
            string("after \(previous) was busy", locale, "Download detail, a voice the download moved to: why; the previous voice's name (design-3 §10).")
        case .manual:
            string("after \(previous) was removed", locale, "Download detail, a voice the person chose with Continue with … after the previous one was removed or turned off; the previous voice's name (design-3 §10).")
        }
    }

    static func editedSince(locale: Locale = .current) -> String {
        string("Made with earlier settings of this voice.", locale, "Download detail: the voice's configuration was edited after the download started, which keeps the settings it started with (design-3 §8.4).")
    }

    static func onDeviceForSome(locale: Locale = .current) -> String {
        string("A few sentences use the on-device voice.", locale, "Download detail: a few sentences could not be downloaded (silent or rejected) and are spoken by the on-device voice (design-3 §4.5).")
    }

    static func continueWith(_ name: String, locale: Locale = .current) -> String {
        string("Continue with \(name)", locale, "Download button after its voice was removed or turned off: go on with this voice (design-3 §6.6).")
    }

    // MARK: - The list (design-3 §8.3)

    /// "4 downloads · 1.2 GB".
    static func listHeader(count: Int, bytes: Int64, locale: Locale = .current) -> String {
        let size = Self.bytes(bytes, locale: locale)
        return string("\(count) downloads · \(size)", locale, "The Downloads list's header: how many downloads and their total size (design-3 §8.3).")
    }

    /// "41 GB free on this iPhone".
    static func freeSpace(_ bytes: Int64, locale: Locale = .current) -> String {
        let size = Self.bytes(bytes, locale: locale)
        return string("\(size) free on this iPhone", locale, "The Downloads list's header: free space on the device (design-3 §8.3).")
    }

    static func sharedFooter(locale: Locale = .current) -> String {
        string("Audio two downloads share is counted once in the total.", locale, "The Downloads list's footer (design-3 §7.6).")
    }

    // MARK: - Confirmations (design-3 §7.5)

    /// "3 hr, 10 min (68 MB) is already downloaded."
    static func cancelMessage(_ record: DownloadRecord, locale: Locale = .current) -> String {
        let time = duration(record.listeningSeconds, locale: locale)
        let size = bytes(record.byteCount, locale: locale)
        return string("\(time) (\(size)) is already downloaded.", locale, "Cancel This Download?: listening time and size already downloaded (design-3 §7.5).")
    }

    /// "15 hr · 324 MB. Downloading it again uses about 108% of the monthly allowance."
    static func deleteMessage(
        seconds: TimeInterval, bytes byteCount: Int64, share: Double?, locale: Locale = .current
    ) -> String {
        let time = duration(seconds, locale: locale)
        let size = bytes(byteCount, locale: locale)
        // Under half a percent reads "about 0%": left out.
        guard let share, share.isFinite, share >= 0.005 else {
            return string("\(time) · \(size).", locale, "Delete This Download?: its listening time and size (design-3 §7.5).")
        }
        let percent = percent(share, locale: locale)
        return string("\(time) · \(size). Downloading it again uses about \(percent) of the monthly allowance.", locale, "Delete This Download?: its listening time and size, and the share of the monthly allowance downloading it again uses (design-3 §7.5).")
    }

    /// Counted characters per TTS character for a download that has counted none yet: every
    /// character counts once (decision 98).
    static let fallbackCountedRatio = 1.0

    /// The share of the monthly allowance downloading it again uses, from its range's
    /// counted characters and `allowance` (`redownloadAllowance`); nil when unknown.
    static func redownloadShare(
        _ records: [DownloadRecord], allowance: Int? = ProviderLimitDefaults.monthlyAllowance
    ) -> Double? {
        guard let allowance, allowance > 0 else { return nil }
        let counted = records.reduce(0.0) { total, record in
            let ratio = record.doneCharacters > 0 && record.countedCharacters > 0
                ? Double(record.countedCharacters) / Double(record.doneCharacters) : fallbackCountedRatio
            return total + Double(record.totalCharacters) * ratio
        }
        guard counted > 0 else { return nil }
        return counted / Double(allowance)
    }

    /// The monthly allowance downloading `records` again counts against: that of the key
    /// their starting voices use (its usage meter's). Nil when a starting voice is gone, is
    /// on a key with no allowance (Standard S0 is billed, as the planner reads it) or has no
    /// meter, or when the records start with voices of different keys.
    static func redownloadAllowance(
        _ records: [DownloadRecord], configs: [ConfigSummary], usage: [UsageMeter]
    ) -> Int? {
        let meters = records.map { record -> UsageMeter? in
            guard let configID = record.voices.first?.configID,
                  let config = configs.first(where: { $0.id == configID }), config.tier != .s0
            else { return nil }
            return usage.first { $0.configIDs.contains(configID) }
        }
        guard let first = meters.first ?? nil, meters.allSatisfy({ $0?.id == first.id }) else { return nil }
        return first.monthlyAllowance
    }

    /// "Delete 3 Downloads?"
    static func deleteAllTitle(count: Int, locale: Locale = .current) -> String {
        string("Delete \(count) Downloads?", locale, "Delete All… of one book: the confirmation's title with how many downloads (design-3 §8.3).")
    }

    // MARK: - Accessibility (design-3 §8.1, §8.5)

    /// The library ring, folded into the row's label.
    static func ring(_ summary: DownloadShelfSummary, locale: Locale = .current) -> String {
        let percent = summary.percent
        switch summary.kind {
        case .downloading:
            return string("Downloading for offline, \(percent) percent", locale, "VoiceOver, the library row: a download runs; its whole percent (design-3 §8.1).")
        case .waiting:
            return string("Download waiting, \(percent) percent", locale, "VoiceOver, the library row: a download waits (for another download, the network or the service); its whole percent.")
        case .paused:
            return string("Download paused, \(percent) percent", locale, "VoiceOver, the library row: a download is paused; its whole percent (design-3 §8.1).")
        case .finished:
            return string("Downloaded for offline", locale, "VoiceOver, the library row: the book has a finished download (design-3 §8.1).")
        }
    }

    static func barLabel(locale: Locale = .current) -> String {
        string("Downloaded part of the book", locale, "VoiceOver label of a download's bar: the gray book with the downloaded parts in blue (design-3 §8.5).")
    }

    /// A chapter as the Downloads screens name it: its title, or "Part N" for an untitled
    /// one, numbered as the contents number it (`ChapterLabel`).
    nonisolated static func chapterName(
        _ title: String, index: Int, untitled: UntitledParts?, locale: Locale = .current
    ) -> String {
        ChapterLabel.name(title, index: index, parts: untitled, locale: locale)
    }

    /// The chapters a download starts and ends in, named (`chapterName`).
    static func startChapter(_ record: DownloadRecord, untitled: UntitledParts?, locale: Locale = .current) -> String {
        chapterName(record.startChapterTitle, index: record.start.chapterIndex, untitled: untitled, locale: locale)
    }

    static func endChapter(_ record: DownloadRecord, untitled: UntitledParts?, locale: Locale = .current) -> String {
        chapterName(record.endChapterTitle, index: record.end.chapterIndex, untitled: untitled, locale: locale)
    }

    /// "From 第十二章 to 第六十三章, 15 hours, you're at 第二十章, In 3 parts".
    static func barValue(
        _ record: DownloadRecord, positionTitle: String?, parts: Int, untitled: UntitledParts?, locale: Locale = .current
    ) -> String {
        let length = duration(record.listeningSeconds, wide: true, locale: locale)
        let from = startChapter(record, untitled: untitled, locale: locale)
        let to = endChapter(record, untitled: untitled, locale: locale)
        var value = string("From \(from) to \(to), \(length)", locale, "VoiceOver value of a download's bar: its first and last chapters and its listening time (design-3 §8.5).")
        if let positionTitle {
            value += ", " + string("you're at \(positionTitle)", locale, "VoiceOver value of a download's bar, added after a comma: the chapter of the listening position (design-3 §8.5).")
        }
        if parts > 1 {
            value += ", " + string("In \(parts) parts", locale, "VoiceOver value of a download's bar, added after a comma: the downloaded audio is in several separate parts (design-3 §8.5).")
        }
        return value
    }

    // MARK: - Lookup

    /// Sentences one after another: a space after a Latin full stop, none after a Chinese
    /// one ("。", "！", "？", "）"), so "…制作。语音和语速…" reads as Chinese does.
    nonisolated static func sentences(_ parts: [String]) -> String {
        var joined = ""
        for part in parts where !part.isEmpty {
            if let last = joined.last, !"。！？；：）」".contains(last) { joined += " " }
            joined += part
        }
        return joined
    }

    /// The catalog's text for `resource` in `locale`'s language. `comment` is the
    /// translator's note; the lane's strings file carries it into the catalog.
    nonisolated static func string(_ resource: LocalizedStringResource, _ locale: Locale, _ comment: StaticString) -> String {
        var resource = resource
        resource.locale = locale
        return String(localized: resource)
    }
}
