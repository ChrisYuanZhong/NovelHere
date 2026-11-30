import AudioCodec
import AudioStore
import CoreModel
import Foundation
import ListeningContracts
import ListeningShared
import TTSPlanning

/// Settles what a killed process left (`AudioStore.reconcile().leftovers`) for
/// `SynthesisScheduler.salvageLeftovers`: each leftover's bytes are analyzed against the
/// sentences it was planned for, found again in today's chapter, as a cut response, and
/// the sink is ended with `fail(keeping:)`. A leftover is never completed from its row; the
/// ledger has booked its request as lost already, and the scheduler credits back what was
/// kept (`UsageLedger.creditSalvagedOrphans`).
enum LeftoverSalvager {
    enum Outcome: Sendable, Equatable {
        /// Ended with audio kept: the TTS text of the sentences kept, which the ledger
        /// counts as received.
        case kept(ttsText: String)
        /// Ended with nothing kept.
        case discarded
        /// The store refused; the next reconciliation hands it back.
        case unsettled
    }

    static func salvage(
        _ leftover: Leftover, bookText: any BookTextSource, secondsPerCharacter: Double
    ) async -> Outcome {
        let planned = leftover.record.piece
        guard let chapter = try? await bookText.chapter(bookID: planned.bookID, index: planned.chapterIndex),
              let piece = piece(planned, in: chapter.sentences) else {
            return await end(leftover.sink, keeping: nil)
        }
        let analysis: AnalyzedAudio
        do {
            // The audio was made at the speed its fingerprint names (design-2 §1.7).
            analysis = try await PieceAnalyzer.analyze(
                bytes: leftover.sink.bytes, sentences: AlignmentSentence.spoken(in: piece, of: chapter.sentences),
                secondsPerCharacter: secondsPerCharacter, speed: SynthesisScheduler.speed(of: planned.fingerprint))
        } catch {
            return await end(leftover.sink, keeping: nil)
        }
        let cut = analysis.salvage()
        let salvage = PiecePlanner(sentences: chapter.sentences, requestSize: RequestSize.range.upperBound)
            .salvage(piece, lastConfirmedEntry: cut?.lastConfirmedEntry)
        guard let keptPiece = salvage.kept, let cut else { return await end(leftover.sink, keeping: nil) }
        let kept = SalvagedAudio(kept: keptPiece, byteCount: cut.byteCount, timing: cut.timing)
        return await end(leftover.sink, keeping: kept, ttsText: keptPiece.ttsText)
    }

    /// `ttsText` is that of the sentences `salvage` keeps; nothing is kept without one.
    private static func end(_ sink: any PieceSink, keeping salvage: SalvagedAudio?, ttsText: String = "") async -> Outcome {
        do {
            return try await sink.fail(keeping: salvage) == nil ? .discarded : .kept(ttsText: ttsText)
        } catch {
            return .unsettled
        }
    }

    /// The planned piece in today's sentences: every entry at its range with its TTS-text
    /// hash, and no other spoken sentence between them. Nil when the chapter text no longer
    /// holds them.
    static func piece(_ planned: StoredPiece, in sentences: [TTSSentence]) -> PlannedPiece? {
        let byStart = Dictionary(
            sentences.enumerated().map { ($1.sentence.range.lowerBound, $0) }, uniquingKeysWith: { first, _ in first })
        var indices: [Int] = []
        for entry in planned.sentences {
            guard let index = byStart[entry.utf16Range.lowerBound], sentences[index].sentence.range == entry.utf16Range,
                  sentences[index].hash == entry.hash else { return nil }
            indices.append(index)
        }
        guard let first = indices.first, let last = indices.last else { return nil }
        let range = first..<last + 1
        guard range.filter({ !sentences[$0].isSkipped }) == indices else { return nil }
        let piece = PiecePlanner(sentences: sentences, requestSize: RequestSize.range.upperBound)
            .firstPiece(in: range, maxCharacters: RequestSize.range.upperBound, prefersParagraphEnd: false)
        return piece?.sentenceRange == range ? piece : nil
    }
}
