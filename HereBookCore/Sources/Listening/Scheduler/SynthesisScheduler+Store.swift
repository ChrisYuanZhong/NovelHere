import CoreModel
import Foundation
import ListeningContracts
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

    /// The size of the store check for `config`: as many bytes as the largest piece it
    /// may buy, at its pace and in its format (design-2 §7.6: 12,000 bytes a second at
    /// High, so the check is not half of what a piece needs).
    func storeProbeBytes(for config: ConfigRoster.Usable) -> Int {
        let seconds = Double(requestSize(of: config)) * secondsPerCharacter(for: config.fingerprint)
        return Int(seconds * Double(SchedulerTuning.bytesPerSecond(of: config.azure)))
    }

    /// The store check for playback: its chapter and the config it would buy from.
    func checkHeldStore(bookID: String) async {
        guard demand.voice != .onDevice, let config = activeConfigID.flatMap(roster.usable) ?? probeCandidates().first
        else { return }
        await checkHeldStore(bookID: bookID, chapterIndex: demand.playhead.chapterIndex, config: config)
    }

    /// The store check, when one is due and text would be bought from a config: a piece
    /// of the chapter with no sentences, as large as the largest piece that config may buy
    /// (`storeProbeBytes`), is written and discarded, and every sink the store refused to
    /// end (`unendedSinks`) is ended with nothing kept. It ends the hold when all of that
    /// passes; otherwise the next one is `storeRetrySeconds` later. Nothing is checked while
    /// offline (rule 1). Whoever would buy next asks: playback with its chapter and config,
    /// or the download with its chapter and frozen voice (design-3 §6.7: a sink that failed
    /// for space holds the download with "Not enough storage" until a recheck finds room).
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
        } catch {
            storeBlockedUntil = now + SchedulerTuning.storeRetrySeconds
            return
        }
        guard await endUnendedSinks() else {
            storeBlockedUntil = now + SchedulerTuning.storeRetrySeconds
            return
        }
        storeBlockedUntil = nil
    }

    /// Ends every sink the store refused to end before, with nothing kept; their ranges
    /// become holes again. True when none is left.
    private func endUnendedSinks() async -> Bool {
        let pending = unendedSinks
        unendedSinks = []
        var left: [UnendedSink] = []
        for unended in pending {
            do {
                _ = try await unended.sink.fail(keeping: nil)
            } catch PieceWriteError.index {
                left.append(unended)
                continue
            } catch {
                // `closed`: its book is gone, and the sink with it.
            }
            audioChanged(in: unended.chapter)
        }
        // A sink refused while these were ended stays for the next check.
        unendedSinks = left + unendedSinks
        return unendedSinks.isEmpty
    }
}
