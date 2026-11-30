import CoreModel
import Foundation
import ListeningShared
import TTSPlanning

// The store hold: no text is bought while the audio store cannot take a piece. A response
// is paid for before its sink opens (`PieceSink`), so buying blind into a full disk spends
// the allowance on audio that cannot be kept; whether the store takes a piece again is
// found out by a check that costs no Azure character.
extension SynthesisScheduler {
    /// A sink could not be opened, written or ended for a book that is still there: no
    /// text until a store check passes, the first `storeRetrySeconds` from now.
    func holdStore() {
        storeBlockedUntil = now + SchedulerTuning.storeRetrySeconds
    }

    /// A play command, the retry tap or a deleted book (space freed): a held store is
    /// checked at the next pass.
    func checkHeldStoreSoon() {
        if storeBlockedUntil != nil { storeBlockedUntil = now }
    }

    /// The store check, when one is due and text would be bought from a config: a piece
    /// of the playing chapter with no sentences, as large as the largest piece that config
    /// may buy, is written and discarded. It ends the hold when it passes; otherwise the
    /// next one is `storeRetrySeconds` later. Nothing is checked while offline (rule 1).
    /// The size of the store check for `config`: as many bytes as the largest piece it
    /// may buy, at its pace and in its format (design-2 §7.6: 12,000 bytes a second at
    /// High, so the check is not half of what a piece needs).
    func storeProbeBytes(for config: ConfigRoster.Usable) -> Int {
        let seconds = Double(requestSize(of: config)) * secondsPerCharacter(for: config.fingerprint)
        return Int(seconds * Double(SchedulerTuning.bytesPerSecond(of: config.azure)))
    }

    func checkHeldStore(bookID: String) async {
        guard demand.voice != .onDevice, let config = activeConfigID.flatMap(roster.usable) ?? probeCandidates().first
        else { return }
        await checkHeldStore(bookID: bookID, chapterIndex: demand.playhead.chapterIndex, config: config)
    }

    /// The store check for whoever would buy next: playback's chapter and config, or the
    /// download's chapter and frozen voice (design-3 §6.7: a sink that failed for space holds
    /// the download with "Not enough storage" until a recheck finds room).
    func checkHeldStore(bookID: String, chapterIndex: Int, config: ConfigRoster.Usable) async {
        guard let due = storeBlockedUntil, due <= now, !gate.isOffline else { return }
        let probe = StoredPiece(
            bookID: bookID, chapterIndex: chapterIndex, utf16Range: 0..<0, sentences: [],
            fingerprint: config.fingerprint, duration: 0, byteCount: 0, createdAt: dependencies.dates.now())
        do {
            let sink = try await dependencies.audioStore.openSink(for: probe)
            do {
                try await sink.append(Data(count: storeProbeBytes(for: config)))
            } catch {
                _ = try? await sink.fail(keeping: nil)
                throw error
            }
            try await sink.fail(keeping: nil)
            storeBlockedUntil = nil
        } catch {
            storeBlockedUntil = now + SchedulerTuning.storeRetrySeconds
        }
    }
}
