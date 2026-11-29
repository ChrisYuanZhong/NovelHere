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
    func checkHeldStore(bookID: String) async {
        guard let due = storeBlockedUntil, due <= now, !gate.isOffline, demand.voice != .onDevice,
              let config = activeConfigID.flatMap(roster.usable) ?? probeCandidates().first else { return }
        let seconds = Double(config.config.requestSize) * secondsPerCharacter(for: config.fingerprint)
        let probe = StoredPiece(
            bookID: bookID, chapterIndex: demand.playhead.chapterIndex, utf16Range: 0..<0, sentences: [],
            fingerprint: config.fingerprint, duration: 0, byteCount: 0, createdAt: dependencies.dates.now())
        do {
            let sink = try await dependencies.audioStore.openSink(for: probe)
            do {
                try await sink.append(Data(count: Int(seconds * Double(SchedulerTuning.audioBytesPerSecond))))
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
