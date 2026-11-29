import Foundation
import ListeningContracts
import Testing
import TTSPlanning
@testable import AudioCodec

/// The aligner on the real responses of spike a. There is no ground truth for them (M0
/// spike b, the comparison with the Speech SDK's sentence events, has not been run), so
/// this reports what the aligner did and checks only what must hold without one.
@Suite(.enabled(if: SpikeAudio.isAvailable, "the spike audio is not on this machine"))
struct SpikeAudioAlignmentReport {
    static let spoken = ["A_80_run1", "A_80_run2", "A_300_run1", "A_300_run2", "A_700_run1", "A_1000_run1"]

    @Test(arguments: spoken)
    func wholeResponse(name: String) async throws {
        let sentences = alignmentSentences(for: try SpikeAudio.text(name))
        let audio = try await PieceAnalyzer.analyze(bytes: GrowingBytes(try SpikeAudio.mp3(name), ended: true), sentences: sentences)
        let timing = audio.wholeTiming()
        let offsets = try #require(timing.sentenceOffsets)
        #expect(offsets.count == sentences.count)
        #expect(!audio.isSilentOrTooShort)
        #expect(zip(offsets, offsets.dropFirst()).allSatisfy { $0.time <= $1.time })

        // Against the character-proportional prior: where each sentence would start if
        // every character took the same time between the first and the last sound.
        let speechStart = audio.leadSilence
        let speechEnd = try #require(timing.speechEnd)
        let total = Double(sentences.reduce(0) { $0 + $1.characterCount })
        var before = 0.0
        var deviations: [(sentence: Int, seconds: Double)] = []
        for index in sentences.indices.dropFirst() {
            before += Double(sentences[index - 1].characterCount)
            let prior = speechStart + (speechEnd - speechStart) * before / total
            if offsets[index].isEntryPoint { deviations.append((index, offsets[index].time - prior)) }
        }
        // The long pauses the text announces (after every sentence but the last, and at
        // sentence-final marks inside sentences) are the longest interior silences; what
        // a cut response can be sure of lies between them and the rest.
        let interior = audio.silences.filter { $0.startSample > 0 && $0.endSample < audio.sampleCount }
            .map(\.duration).sorted(by: >)
        let announced = sentences.count - 1 + sentences.reduce(0) { $0 + $1.innerPauseCount }
        let shortestAnnounced = try #require(interior.prefix(announced).last)
        let longestOther = interior.dropFirst(announced).first ?? 0
        print(String(format: "pauses %@: %d announced, the shortest %.2f s; the longest other silence %.2f s",
                     name, announced, shortestAnnounced, longestOther))
        #expect(longestOther < SentenceAligner.minimumSureEndSecondsWhenNotWhole)
        #expect(shortestAnnounced >= SentenceAligner.minimumSureEndSecondsWhenNotWhole)

        let confident = offsets.dropFirst().filter(\.isEntryPoint).count
        let worst = deviations.sorted { abs($0.seconds) > abs($1.seconds) }.prefix(3)
            .map { "sentence \($0.sentence): \(String(format: "%+.2f", $0.seconds)) s" }.joined(separator: ", ")
        let pauses = audio.alignment(isComplete: true).placements.dropLast().compactMap { $0?.silence.duration }
        print("""
            alignment \(name): \(sentences.count) sentences, \(String(format: "%.1f", audio.duration)) s, \
            \(audio.silences.count) silences; \(confident) of \(sentences.count - 1) boundaries confident, \
            assigned pauses \(String(format: "%.2f", pauses.min() ?? 0))-\(String(format: "%.2f", pauses.max() ?? 0)) s; \
            lead \(String(format: "%.3f", audio.leadSilence)) s, trailing \(String(format: "%.3f", audio.trailingSilence)) s, \
            level \(String(format: "%.1f", audio.speechLevelDBFS ?? .nan)) dBFS; \
            worst against the prior: \(worst.isEmpty ? "-" : worst)
            """)
        if ProcessInfo.processInfo.environment["HB_ALIGN_DETAIL"] != nil {
            let placements = audio.alignment(isComplete: true).placements
            for index in sentences.indices {
                let p = placements[index]
                print(String(format: "   %2d chars %3d strong %d  start %7.2f conf %.2f  ends in silence %@", index,
                             sentences[index].characterCount, sentences[index].expectsLongPause ? 1 : 0, offsets[index].time,
                             offsets[index].confidence,
                             p.map { String(format: "%.2f+%.2f (%.2f)", $0.silence.start, $0.silence.duration, $0.certainty) } ?? "none"))
            }
        }
    }

    /// Every response cut at many places: what is kept must be a sentence end of the
    /// whole response's alignment, cut inside that end's silence, and never more than
    /// what had arrived.
    @Test(arguments: spoken, [0.2, 0.14, 0.28])
    func cutResponse(name: String, secondsPerCharacter: Double) async throws {
        let sentences = alignmentSentences(for: try SpikeAudio.text(name))
        let mp3 = try SpikeAudio.mp3(name)
        let whole = try await PieceAnalyzer.analyze(bytes: GrowingBytes(mp3, ended: true), sentences: sentences)
        let placements = whole.alignment(isComplete: true).placements.map { $0! }

        var cuts = 0, keptSentences = 0, receivedSentences = 0, lateCuts = 0
        // A dozen cuts per response; HB_ALIGN_DENSE=1 cuts every 2,003 bytes (a third of a second).
        let isDense = ProcessInfo.processInfo.environment["HB_ALIGN_DENSE"] != nil
        for received in stride(from: 5_000, to: mp3.count, by: isDense ? 2_003 : mp3.count / 12 + 37) {
            let audio = try await PieceAnalyzer.analyze(
                bytes: GrowingBytes(mp3.prefix(received), ended: true), sentences: sentences,
                secondsPerCharacter: secondsPerCharacter)
            // Sentences whose closing silence had fully arrived.
            let arrived = placements.dropLast().prefix { $0.silence.end <= audio.duration }.count
            cuts += 1
            receivedSentences += arrived
            let salvaged = audio.salvage()
            if ProcessInfo.processInfo.environment["HB_ALIGN_DETAIL"] != nil, (salvaged?.lastConfirmedEntry ?? -1) + 1 < arrived {
                let partial = audio.alignment(isComplete: false).placements
                let line = partial.prefix(arrived + 1).map { $0.map { String(format: "%.1f(%.2f)", $0.silence.start, $0.certainty) } ?? "-" }
                print(String(format: "   LOW %@ hint %.2f received %.2f s arrived %d: ", name, secondsPerCharacter, audio.duration, arrived)
                      + line.joined(separator: " "))
            }
            guard let cut = salvaged else { continue }
            let kept = cut.lastConfirmedEntry + 1
            keptSentences += kept
            if kept > arrived { lateCuts += 1 }
            let silence = placements[cut.lastConfirmedEntry].silence
            if ProcessInfo.processInfo.environment["HB_ALIGN_DETAIL"] != nil,
               !(cut.timing.duration > silence.start && cut.timing.duration <= silence.end + 0.03) {
                let used = audio.alignment(isComplete: false).placements[cut.lastConfirmedEntry]!
                print(String(format: "   BAD %@ hint %.2f received %.2f s: kept %d, used silence %.2f+%.2f (%.2f), true %.2f+%.2f; arrived %d",
                             name, secondsPerCharacter, audio.duration, kept, used.silence.start, used.silence.duration,
                             used.certainty, silence.start, silence.duration, arrived))
            }
            #expect(cut.byteCount <= received && cut.byteCount % 144 == 0)
            // Inside that silence; when the audio ends in it, everything is kept, which
            // may be a few samples more than the whole response's silence.
            #expect(cut.timing.duration > silence.start && cut.timing.duration <= silence.end + 0.03, "\(name) cut at \(received)")
            #expect(cut.timing.speechEnd == silence.start)
            #expect(cut.timing.sentenceOffsets?.count == kept)
            #expect(cut.byteCount == MP3StreamFormat.azureDefault.byteCount(keepingSeconds: cut.timing.duration))
        }
        print("""
            salvage \(name) at \(secondsPerCharacter) s/char: \(cuts) cuts, kept \(keptSentences) of the \
            \(receivedSentences) sentences whose closing silence had arrived, \(lateCuts) cuts inside a closing silence
            """)
    }
}
