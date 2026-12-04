import Foundation
import ListeningContracts
import TTSPlanning

/// Where the sentences of a piece lie in its audio (PLAN 6.4 step 2).
struct SentenceAlignment: Equatable {
    /// The silence a sentence ends in, and how sure that is.
    struct Placement: Equatable {
        var silence: SilenceRun
        /// 0...1: how much worse the best alignment that does not end the sentence here is.
        /// In audio that is not whole, below `SentenceTiming.entryConfidence` unless the end
        /// also passes the aligner's checks for such audio (a silence no comma makes, a
        /// time that fits the sentences).
        var certainty: Double

        /// Where the next sentence is entered: late in the silence, so that the soft
        /// onset of its first sound is kept, but never in its first half.
        var entryTime: TimeInterval {
            max(silence.start + silence.duration / 2, silence.end - SentenceAligner.entryLeadSeconds)
        }
    }

    /// One per sentence: where it starts.
    var offsets: [StoredPiece.SentenceOffset]
    /// One per sentence: the silence it ends in, nil when none was assigned. For the last
    /// sentence that is the silence the audio ends in.
    var placements: [Placement?]
}

/// Assigns the ends of a piece's sentences to the silences found in its audio, all at
/// once, by dynamic programming over (sentence end, silence) pairs in order (PLAN 6.4).
///
/// What it weighs:
/// - **Speaking time.** Between two assigned silences lies the speech of the sentences
///   between them, expected to last their character count times the piece's speaking rate
///   (the character-proportional prior, applied from one silence to the next so that an
///   error does not add up over the piece). A whole response gives its rate itself. For
///   one still arriving the rate is taken from its long pauses, which are, in order, the places where
///   the text has sentence-final punctuation; the caller's figure only weighs in.
/// - **The silence.** A sentence that ends with 。！？ or a paragraph is expected to end in
///   a long pause; "long" is measured on the piece (the median of its longest pauses), so
///   a slower or faster voice needs no other numbers. Of a response still arriving only
///   silences longer than the default count, so that a comma's pause never becomes the measure. A
///   pause that is long enough is worth more than leaving the end unassigned, a short one
///   less.
/// - **What does not fit the text.** A long silence that is left over is most likely a
///   sentence end that was missed, and a sentence end without a pause is rare: both cost.
///   Sentence-final punctuation inside a sentence (`AlignmentSentence.innerPauseCount`)
///   announces a long silence that is not a sentence end, and a sentence that lacks it
///   has probably not ended yet.
///
/// A sentence end may stay unassigned (the voice made no pause there); its time is then
/// shared out by character count between its neighbors: an estimate, whose error grows
/// with the distance to the nearest assigned silence and can be seconds. It is no entry
/// point; in a stored piece the coordinator enters one only where a unit would otherwise
/// last more than two sentences (`PieceLayout.boundedUnits`, decision 81).
/// The certainty of an assignment is how much more the best alignment without it costs. In
/// audio that is not whole (a response still arriving), an end must also lie in a silence
/// no comma makes and take a time that fits its text (`canEndBeSure`) before the audio is
/// entered there. Where that misses, a highlight or an entry is off; nothing else follows
/// from it: nothing of a response that is not whole is kept (decision 81).
///
/// The weights were set on the six spoken responses of M0 spike a and on built audio.
/// There is no ground truth for real speech yet (spike b).
///
/// **Speed** (design-2 §1.7). The absolute pause thresholds were tuned on 1× audio: the
/// default long pause, the shortest sure end of audio that is not whole, and the shortest
/// silence audio may be entered at. For audio made faster than 1× (`speed`, the SSML
/// prosody rate) each is divided by the speed (`SentenceTiming.pauseDivisor`); below 1×
/// the 1× values stay. Everything else is measured on the piece itself.
///
/// Called by `AnalyzedAudio`, on the silences `PCMAnalysisPass` collected.
struct SentenceAligner {
    /// How far before the end of its silence a sentence is entered.
    static let entryLeadSeconds: TimeInterval = 0.050
    /// The long pause assumed when the audio shows none.
    static let defaultPauseSeconds: TimeInterval = 0.6
    /// In audio that is not whole, the shortest silence a sentence end is ever sure in.
    /// Without the text that follows, only its length tells a comma's pause from the end
    /// of a sentence, and few pauses may have arrived to compare it with. It lies between
    /// the longest silence of the spike responses that is no long pause the text announces
    /// and the shortest one that is (`SpikeAudioAlignmentReport`: 0.30 s and 0.58 s).
    static let minimumSureEndSecondsWhenNotWhole: TimeInterval = 0.45
    /// A silence left over (no sentence end is assigned to it) costs nothing up to this
    /// share of the piece's long pause ...
    private static let unusedCostStartShare = 0.45
    /// ... and its cost grows over this further share of the long pause to the full
    /// `unusedPenalty`, reached at 85%.
    private static let unusedCostRampShare = 0.4
    /// In audio that is not whole, the silences taken for the text's long pauses when its
    /// rate is measured (`rate(of:from:longPause:sentences:characters:hint:)`): those of at
    /// least this share of the long pause.
    private static let rateLongPauseShare = 0.6

    /// Sentence ends in a row that may stay unassigned between two assigned ones.
    private static let maximumSkip = 8
    /// What a long pause is worth at a sentence end that expects one, and a clear pause at
    /// one that does not. The unit is that of the duration cost: half a squared deviation
    /// in standard deviations.
    private static let strongGain = 8.0
    private static let weakGain = 4.0
    private static let unusedPenalty = 6.0
    private static let missingPausePenalty = 4.0
    /// A cost margin of this much is a certainty of 1 - 1/e.
    private static let certaintyScale = 4.0

    let sentences: [AlignmentSentence]
    /// Every silence of the audio, in order.
    let silences: [SilenceRun]
    let sampleCount: Int
    /// The response is whole: its last sentence ends where the trailing silence starts.
    let isComplete: Bool
    /// Seconds of audio per character, pauses included; used when the response is not whole.
    let secondsPerCharacter: Double
    /// The speed the audio was made at (the SSML prosody rate); 1 for 1× audio.
    var speed: Double = 1

    /// `defaultPauseSeconds` at this speed.
    var defaultPause: TimeInterval { Self.defaultPauseSeconds / SentenceTiming.pauseDivisor(speed: speed) }
    /// `minimumSureEndSecondsWhenNotWhole` at this speed.
    var minimumSureEndWhenNotWhole: TimeInterval {
        Self.minimumSureEndSecondsWhenNotWhole / SentenceTiming.pauseDivisor(speed: speed)
    }
    /// `SentenceTiming.minimumEntrySilenceSeconds` at this speed.
    var minimumEntrySilence: TimeInterval { SentenceTiming.minimumEntrySilenceSeconds(speed: speed) }

    func align() -> SentenceAlignment {
        let model = Model(self)
        return model.alignment(for: model.solve())
    }
}

// MARK: - The model

private extension SentenceAligner {
    /// A sentence end assigned to a candidate silence: one step of a path from the start
    /// of the audio to its end.
    struct Node {
        var boundary: Int
        var silence: Int
    }

    struct Solution {
        /// Per sentence end: the candidate silence assigned to it and the cost margin over
        /// the best alignment that does not make this assignment.
        var assigned: [(silence: Int, margin: Double)?]
    }

    struct Model {
        let sentences: [AlignmentSentence]
        let isComplete: Bool
        let duration: TimeInterval
        let speechStart: TimeInterval
        /// The silences a sentence may end in.
        let candidates: [SilenceRun]
        /// Complete audio: where the last sentence ends.
        let speechEnd: TimeInterval
        let trailing: SilenceRun?
        /// Sentence ends that are assigned: all but the last for complete audio (it is
        /// fixed at `speechEnd`), all of them otherwise.
        let boundaryCount: Int
        /// `characters[k]`: characters of the first `k` sentences.
        let characters: [Int]
        /// `innerPauses[k]`: long pauses expected inside the first `k` sentences.
        let innerPauses: [Int]
        /// `strongEnds[k]`: ends among those of the first `k` sentences that expect a long
        /// pause (`isStrong`), so that `skipCost` counts a range without walking it.
        let strongEnds: [Int]
        /// Seconds per character between silences, and with the pauses.
        let speechRate: Double
        let fullRate: Double
        let referencePause: TimeInterval
        /// The aligner's speed-scaled thresholds.
        let minimumSureEnd: TimeInterval
        let minimumEntrySilence: TimeInterval
        /// `unusedBefore[r]`: what leaving the first `r` candidates unassigned costs.
        let unusedBefore: [Double]
        /// Per boundary, the candidates it may be assigned to.
        let windows: [Range<Int>]
        let nodeBase: [Int]

        init(_ aligner: SentenceAligner) {
            let sentences = aligner.sentences
            let duration = CanonicalAudio.seconds(forSamples: aligner.sampleCount)
            var interior = aligner.silences[...]
            var speechStart = 0.0
            if let first = interior.first, first.startSample == 0 {
                speechStart = first.end
                interior = interior.dropFirst()
            }
            var trailing: SilenceRun?
            if aligner.isComplete, let last = interior.last, last.endSample >= aligner.sampleCount {
                trailing = last
                interior = interior.dropLast()
            }
            let candidates = Array(interior)
            let speechEnd = trailing?.start ?? duration
            let boundaryCount = aligner.isComplete ? max(sentences.count - 1, 0) : sentences.count
            let characters = sentences.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1.characterCount) }
            let innerPauses = sentences.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1.innerPauseCount) }
            let strongEnds = sentences.indices.reduce(into: [0]) { counts, index in
                counts.append(counts[index] + (Self.isStrong(index, of: sentences) ? 1 : 0))
            }
            let total = Double(max(characters[sentences.count], 1))
            // Long pauses in the text: after every sentence but the last that ends as one,
            // and inside sentences.
            let pauses = sentences.indices.map { index in
                sentences[index].innerPauseCount + (index + 1 < sentences.count && sentences[index].expectsLongPause ? 1 : 0)
            }

            // The long pause of this voice, measured on the piece. A whole response holds
            // as many as its text has places for one.
            let longest = candidates.map(\.duration).sorted(by: >).prefix(pauses.reduce(0, +))
            let pause = aligner.isComplete
                ? (longest.isEmpty ? aligner.defaultPause : longest[longest.count / 2])
                : Self.longPause(
                    ofAudioThatIsNotWhole: candidates, sampleCount: aligner.sampleCount, defaultPause: aligner.defaultPause)
            let referencePause = min(max(pause, 0.2), 1.2)

            let fullRate: Double
            if aligner.isComplete {
                let span = max(speechEnd - speechStart, 0)
                fullRate = span / total
                speechRate = max((span - longest.reduce(0, +)) / total, fullRate / 2)
            } else {
                fullRate = Self.rate(
                    of: candidates, from: speechStart, longPause: referencePause, sentences: sentences,
                    characters: characters, hint: aligner.secondsPerCharacter)
                speechRate = max(fullRate - referencePause * Double(pauses.reduce(0, +)) / total, fullRate / 2)
            }

            // A silence left over costs from 45% of the long pause on, in full from 85%.
            var unused = [0.0]
            for candidate in candidates {
                let excess = (candidate.duration - SentenceAligner.unusedCostStartShare * referencePause)
                    / (SentenceAligner.unusedCostRampShare * referencePause)
                unused.append(unused[unused.count - 1] + SentenceAligner.unusedPenalty * min(max(excess, 0), 1))
            }

            // A sentence end is looked for within 3 s of where the characters before it
            // put it, and 10% further for every second it is away from a fixed end.
            var windows: [Range<Int>] = []
            var lower = 0
            for boundary in 0..<boundaryCount {
                let prior = speechStart + fullRate * Double(characters[boundary + 1])
                let fromEnd = aligner.isComplete ? speechEnd - prior : .infinity
                let reach = 3 + 0.1 * max(min(prior - speechStart, fromEnd), 0)
                while lower < candidates.count, candidates[lower].end < prior - reach { lower += 1 }
                var upper = lower
                while upper < candidates.count, candidates[upper].start <= prior + reach { upper += 1 }
                windows.append(lower..<upper)
            }

            self.sentences = sentences
            isComplete = aligner.isComplete
            self.duration = duration
            self.speechStart = speechStart
            self.candidates = candidates
            self.speechEnd = speechEnd
            self.trailing = trailing
            self.boundaryCount = boundaryCount
            self.characters = characters
            self.innerPauses = innerPauses
            self.strongEnds = strongEnds
            self.fullRate = fullRate
            self.referencePause = referencePause
            minimumSureEnd = aligner.minimumSureEndWhenNotWhole
            minimumEntrySilence = aligner.minimumEntrySilence
            unusedBefore = unused
            self.windows = windows
            nodeBase = windows.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1.count) }
        }

        /// The long pause of audio that is not whole. It is not known how many long pauses
        /// have arrived, and in the first sentences of a piece a comma or two can outnumber
        /// them, which would make a comma's pause the measure of a sentence end. So only
        /// silences longer than the default pause count, and only those that have ended
        /// (the one the audio ends in may have been cut short); the upper median of them,
        /// never less than the default.
        private static func longPause(
            ofAudioThatIsNotWhole candidates: [SilenceRun], sampleCount: Int, defaultPause: TimeInterval
        ) -> TimeInterval {
            let long = candidates
                .filter { $0.endSample < sampleCount && $0.duration >= defaultPause }
                .map(\.duration).sorted(by: >)
            return long.isEmpty ? defaultPause : long[(long.count - 1) / 2]
        }

        /// Seconds per character, pauses included, of audio that is not whole.
        ///
        /// The caller's figure may be far off (another voice, a rate setting), and a wrong
        /// rate misplaces every sentence. The audio has its own evidence, which needs no
        /// rate: its long pauses are, in order, the places where the text has sentence-
        /// final punctuation. The time up to the last long pause over the characters up
        /// to as many such places is the rate; a pause too many or too few changes it by
        /// one sentence in all of them. The caller's figure is weighed in as one sentence
        /// of average length, and stands alone while no long pause has arrived.
        private static func rate(
            of candidates: [SilenceRun], from speechStart: TimeInterval, longPause: TimeInterval,
            sentences: [AlignmentSentence], characters: [Int], hint: Double
        ) -> Double {
            let long = candidates.filter { $0.duration >= SentenceAligner.rateLongPauseShare * longPause }
            guard let last = long.last, !sentences.isEmpty else { return hint }
            // The characters in front of the text's `long.count`-th place for a long pause.
            var remaining = long.count
            var spoken = 0.0
            for (index, sentence) in sentences.enumerated() {
                let places = sentence.innerPauseCount + (sentence.expectsLongPause || index == sentences.count - 1 ? 1 : 0)
                if remaining > places {
                    remaining -= places
                    spoken = Double(characters[index + 1])
                    continue
                }
                // Inside this sentence, whose inner places are taken to be evenly spread.
                let share = remaining > sentence.innerPauseCount ? 1 : Double(remaining) / Double(sentence.innerPauseCount + 1)
                spoken = Double(characters[index]) + share * Double(sentence.characterCount)
                remaining = 0
                break
            }
            guard remaining == 0, spoken > 0, last.end > speechStart else { return hint }
            let hintWeight = Double(characters[sentences.count]) / Double(sentences.count)
            let measured = (last.end - speechStart) / spoken
            return exp((log(hint) * hintWeight + log(measured) * spoken) / (hintWeight + spoken))
        }

        // MARK: Costs

        private func isStrong(_ boundary: Int) -> Bool {
            Self.isStrong(boundary, of: sentences)
        }

        private static func isStrong(_ boundary: Int, of sentences: [AlignmentSentence]) -> Bool {
            // The end of the last sentence of a response is the end of what was asked for.
            boundary == sentences.count - 1 || sentences[boundary].expectsLongPause
        }

        /// What assigning `boundary` to a silence of this length is worth; negative for a
        /// pause that is too short to be the one expected there.
        private func gain(_ boundary: Int, _ silence: SilenceRun) -> Double {
            if isStrong(boundary) {
                // Full for three quarters of the piece's long pause, nothing for half of
                // it, and below that a little worse than leaving the end unassigned.
                let fit = (silence.duration - 0.5 * referencePause) / (0.25 * referencePause)
                return SentenceAligner.strongGain * min(max(fit, -0.55), 1)
            }
            // A sentence cut by length ends at a comma: a clear pause of half the long
            // one is all that can be expected.
            let fit = (silence.duration - 0.18 * referencePause) / (0.3 * referencePause)
            return SentenceAligner.weakGain * min(max(fit, -0.5), 1)
        }

        /// What the sentence ends `range` cost when they are left unassigned: the voice
        /// made no pause where the text has sentence-final punctuation, which is rare.
        private func skipCost(_ range: Range<Int>) -> Double {
            SentenceAligner.missingPausePenalty * Double(strongEnds[range.upperBound] - strongEnds[range.lowerBound])
        }

        /// What it costs that `seconds` lie between two assigned silences (or an end of
        /// the audio) where the sentences `range` were expected, with `unused` as the
        /// penalty of the silences in between. The long pauses expected inside those
        /// sentences add to the time and excuse as many long silences; one long silence
        /// too many is a sentence end that was missed, one too few a sentence that has
        /// not ended.
        private func spanCost(_ seconds: TimeInterval, sentences range: Range<Int>, unused: Double) -> Double {
            let inner = Double(innerPauses[range.upperBound] - innerPauses[range.lowerBound])
            return deviationCost(seconds, expected: expectedSeconds(of: range, pace: speechRate))
                + abs(unused - SentenceAligner.unusedPenalty * inner)
        }

        /// What the sentences `range` take at `pace` seconds of speech per character, the
        /// long pauses expected inside them included.
        private func expectedSeconds(of range: Range<Int>, pace: Double) -> TimeInterval {
            pace * Double(characters[range.upperBound] - characters[range.lowerBound])
                + referencePause * Double(innerPauses[range.upperBound] - innerPauses[range.lowerBound])
        }

        /// Half the squared deviation in standard deviations; one standard deviation is a
        /// quarter of a second and 12% of the expected time.
        private func deviationCost(_ seconds: TimeInterval, expected: TimeInterval) -> Double {
            let deviation = (seconds - expected) / (0.25 + 0.12 * expected)
            return 0.5 * deviation * deviation
        }

        /// The same for the audio after the last assigned silence of a response that was
        /// cut: `seconds` of the sentences from `first` on, of which any part may be
        /// missing. Only more audio than their text accounts for costs, and long silences
        /// beyond those expected inside the sentences that can have begun. Once every
        /// sentence has ended there is no text left to speak: sound after that means the
        /// last end was put too early, and costs what a missed sentence end does.
        private func openSpanCost(_ seconds: TimeInterval, sentencesFrom first: Int, unused: Double) -> Double {
            var begun = first
            while begun < sentences.count, speechRate * Double(characters[begun] - characters[first]) < seconds { begun += 1 }
            let inner = Double(innerPauses[begun] - innerPauses[first])
            let leftOver = max(unused - SentenceAligner.unusedPenalty * inner, 0)
            let expected = expectedSeconds(of: first..<sentences.count, pace: speechRate)
            let pastTheText = first == sentences.count && seconds > 0 ? SentenceAligner.unusedPenalty : 0
            return leftOver + pastTheText + (seconds > expected ? deviationCost(seconds, expected: expected) : 0)
        }

        /// From the silence of `from` (nil: the start of the audio) to that of `to`.
        private func stepCost(from: Node?, to: Node) -> Double {
            let silence = candidates[to.silence]
            let since = from.map { candidates[$0.silence].end } ?? speechStart
            let skipped = unusedBefore[to.silence] - unusedBefore[from.map { $0.silence + 1 } ?? 0]
            let spoken = (from.map { $0.boundary + 1 } ?? 0)..<(to.boundary + 1)
            return spanCost(silence.start - since, sentences: spoken, unused: skipped)
                + skipCost(spoken.dropLast()) - gain(to.boundary, silence)
        }

        /// From the silence of `from` to the end of the audio.
        private func endCost(from: Node?) -> Double {
            let since = from.map { candidates[$0.silence].end } ?? speechStart
            let firstUnused = from.map { $0.silence + 1 } ?? 0
            let skipped = unusedBefore[candidates.count] - unusedBefore[firstUnused]
            let rest = (from.map { $0.boundary + 1 } ?? 0)..<sentences.count
            if isComplete {
                return spanCost(speechEnd - since, sentences: rest, unused: skipped) + skipCost(rest.dropLast())
            }
            // What was received after the last assigned end is the start of the rest of
            // the text; a silence the audio ends in is not speech.
            var end = duration
            if let last = candidates.last, last.endSample >= CanonicalAudio.sampleCount(forSeconds: duration),
               candidates.count - 1 >= firstUnused {
                end = last.start
            }
            return openSpanCost(max(end - since, 0), sentencesFrom: rest.lowerBound, unused: skipped)
        }

        // MARK: Search

        private func index(_ node: Node) -> Int { nodeBase[node.boundary] + node.silence - windows[node.boundary].lowerBound }

        /// Calls `body` with every node a path may come from on its way to `node`.
        private func forEachPredecessor(of node: Node, _ body: (Node) -> Void) {
            for boundary in max(0, node.boundary - SentenceAligner.maximumSkip)..<node.boundary {
                for silence in windows[boundary] where silence < node.silence {
                    body(Node(boundary: boundary, silence: silence))
                }
            }
        }

        private func forEachNode(reversed: Bool = false, _ body: (Node) -> Void) {
            let boundaries = reversed ? Array((0..<boundaryCount).reversed()) : Array(0..<boundaryCount)
            for boundary in boundaries {
                for silence in windows[boundary] { body(Node(boundary: boundary, silence: silence)) }
            }
        }

        func solve() -> Solution {
            let count = nodeBase[boundaryCount]
            // Cheapest way from the start of the audio to each node, and on to the end.
            var forward = [Double](repeating: .infinity, count: count)
            var backward = [Double](repeating: .infinity, count: count)
            var cameFrom = [Int](repeating: -1, count: count)
            var nodes = [Node](repeating: Node(boundary: 0, silence: 0), count: count)

            forEachNode { node in
                let this = index(node)
                nodes[this] = node
                forward[this] = stepCost(from: nil, to: node)
                forEachPredecessor(of: node) { previous in
                    let cost = forward[index(previous)] + stepCost(from: previous, to: node)
                    if cost < forward[this] {
                        forward[this] = cost
                        cameFrom[this] = index(previous)
                    }
                }
            }
            forEachNode(reversed: true) { node in
                let this = index(node)
                backward[this] = min(backward[this], endCost(from: node))
                forEachPredecessor(of: node) { previous in
                    let cost = stepCost(from: previous, to: node) + backward[this]
                    backward[index(previous)] = min(backward[index(previous)], cost)
                }
            }

            var best = endCost(from: nil)
            var last = -1
            for this in 0..<count where forward[this] + backward[this] < .infinity {
                let cost = forward[this] + endCost(from: nodes[this])
                if cost < best {
                    best = cost
                    last = this
                }
            }

            // The cheapest alignment that leaves each boundary unassigned: a path that
            // steps over it, or one that ends before it.
            var without = [Double](repeating: endCost(from: nil), count: boundaryCount)
            forEachNode { node in
                let this = index(node)
                let onward = backward[this]
                if node.boundary > 0 {
                    let direct = stepCost(from: nil, to: node) + onward
                    for skipped in 0..<node.boundary { without[skipped] = min(without[skipped], direct) }
                }
                forEachPredecessor(of: node) { previous in
                    guard previous.boundary + 1 < node.boundary else { return }
                    let cost = forward[index(previous)] + stepCost(from: previous, to: node) + onward
                    for skipped in (previous.boundary + 1)..<node.boundary { without[skipped] = min(without[skipped], cost) }
                }
            }
            var endingBefore = Double.infinity
            for boundary in 0..<boundaryCount {
                without[boundary] = min(without[boundary], endingBefore)
                for silence in windows[boundary] {
                    let node = Node(boundary: boundary, silence: silence)
                    endingBefore = min(endingBefore, forward[index(node)] + endCost(from: node))
                }
            }

            var assigned = [(silence: Int, margin: Double)?](repeating: nil, count: boundaryCount)
            var cursor = last
            while cursor >= 0 {
                let node = nodes[cursor]
                var alternative = without[node.boundary]
                for silence in windows[node.boundary] where silence != node.silence {
                    let other = index(Node(boundary: node.boundary, silence: silence))
                    alternative = min(alternative, forward[other] + backward[other])
                }
                assigned[node.boundary] = (node.silence, max(alternative - best, 0))
                cursor = cameFrom[cursor]
            }
            return Solution(assigned: assigned)
        }

        // MARK: Result

        func alignment(for solution: Solution) -> SentenceAlignment {
            var placements: [SentenceAlignment.Placement?] = []
            var previous: (boundary: Int, end: TimeInterval) = (-1, speechStart)
            // Speech seconds and characters of the sentences up to the previous assigned end.
            var spokenBefore: (seconds: TimeInterval, characters: Int) = (0, 0)
            for (boundary, assignment) in solution.assigned.enumerated() {
                guard let assignment else {
                    placements.append(nil)
                    continue
                }
                let silence = candidates[assignment.silence]
                let certainty = 1 - exp(-assignment.margin / SentenceAligner.certaintyScale)
                let spoken = (previous.boundary + 1)..<(boundary + 1)
                let seconds = silence.start - previous.end
                let pace = spokenBefore.characters > 0 ? spokenBefore.seconds / Double(spokenBefore.characters) : speechRate
                let canBeSure = isComplete || canEndBeSure(in: silence, after: seconds, sentences: spoken, pace: pace)
                placements.append(SentenceAlignment.Placement(
                    silence: silence, certainty: canBeSure ? certainty : min(certainty, SentenceTiming.entryConfidence.nextDown)))
                // Their time without the long pauses expected inside them (pace 0).
                spokenBefore.seconds += max(seconds - expectedSeconds(of: spoken, pace: 0), 0)
                spokenBefore.characters += characters[spoken.upperBound] - characters[spoken.lowerBound]
                previous = (boundary, silence.end)
            }
            if isComplete, !sentences.isEmpty {
                placements.append(trailing.map { SentenceAlignment.Placement(silence: $0, certainty: 1) })
            }

            var offsets: [StoredPiece.SentenceOffset] = []
            if !sentences.isEmpty { offsets.append(StoredPiece.SentenceOffset(time: 0, confidence: 1)) }
            for sentence in sentences.indices.dropFirst() {
                if let placement = placements[sentence - 1] {
                    let ceiling = placement.silence.duration >= minimumEntrySilence
                        ? 1 : SentenceTiming.entryConfidence.nextDown
                    offsets.append(StoredPiece.SentenceOffset(
                        time: placement.entryTime, confidence: min(placement.certainty, ceiling)))
                } else {
                    offsets.append(StoredPiece.SentenceOffset(
                        time: estimatedStart(of: sentence, placements: placements), confidence: 0))
                }
            }
            return SentenceAlignment(offsets: offsets, placements: placements)
        }

        /// Whether a sentence end in audio that is not whole may be sure: placed in
        /// `silence`, `seconds` after the previous assigned silence, the sentences `range`
        /// ending there, the sentences before them spoken at `pace`.
        ///
        /// Without the text that follows, a long silence is a sentence end on its own
        /// evidence, which outweighs time by far in the search: a sentence that seems to
        /// end at a third of its length still wins over a long pause nobody announced. And
        /// the rate of such audio is measured from its long pauses, this one among them,
        /// so it agrees with the very end it is asked about. Two things are asked of a
        /// sure end besides: a silence no comma makes, and a time that fits its sentences,
        /// at the pace of the sentences before them, better than an unannounced pause
        /// would explain the silence (`unusedPenalty`: about 3.5 standard deviations).
        /// The first sentence has nothing before it and is measured at the piece's rate.
        private func canEndBeSure(
            in silence: SilenceRun, after seconds: TimeInterval, sentences range: Range<Int>, pace: Double
        ) -> Bool {
            silence.duration >= minimumSureEnd
                && deviationCost(seconds, expected: expectedSeconds(of: range, pace: pace)) <= SentenceAligner.unusedPenalty
        }

        /// Where a sentence whose start was not found begins: between the assigned
        /// silences around it, by the characters in between; after the last assigned one,
        /// by the speaking rate.
        private func estimatedStart(of sentence: Int, placements: [SentenceAlignment.Placement?]) -> TimeInterval {
            let before = (0..<(sentence - 1)).last { placements[$0] != nil }
            let after = (sentence..<placements.count).first { placements[$0] != nil }
            let from = before.flatMap { placements[$0]?.silence.end } ?? speechStart
            let firstSentence = before.map { $0 + 1 } ?? 0
            let spoken = Double(characters[sentence] - characters[firstSentence])
            guard let after, let to = placements[after]?.silence.start else {
                return from + fullRate * spoken
            }
            let span = Double(max(characters[after + 1] - characters[firstSentence], 1))
            return from + max(to - from, 0) * spoken / span
        }
    }
}
