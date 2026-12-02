#if DEBUG
    import CoreModel
    import OSLog
    import QuartzCore
    import UIKit

    /// The simulator check of Back to Listening Position (requests-7 decision 58;
    /// `-HBReturnBench 1`, Debug builds only), once per process, two seconds after the reader
    /// first comes to rest, in whatever page turn it opened in. A paused listening sentence is
    /// put in a chapter some way into the book (chapter 20, or the middle one of a shorter
    /// book), then for each case the text jumps away as the contents would, rests, and the
    /// reader's own Back to Listening Position runs. The sentence in the middle of its
    /// chapter: near (the sentence a little above the place), far in the chapter (from its
    /// start), and from another chapter six before and six after (the scrolling text has
    /// neither laid out); then the chapter's first and last sentences from either side.
    /// Each return is measured over its first 0.8 s by a display link: the frames, those
    /// dropped (a display frame the link missed), when the text came to rest, and whether the
    /// sentence is then on screen (log category ReturnBench). The scrolling text also logs
    /// each glide (`GlideTrace`: its distance, the part set at once, its frames, those
    /// dropped and those with a slice still blank). `-HBReturnBench double` (decision 69):
    /// each case reveals twice, 30 ms apart, as one Play's two reveals do; the log counts the
    /// glides started (expected 1 in the scrolling text).
    final class ReturnBench {
        private static let logger = Logger(subsystem: "com.chriszhong.HereBook", category: "ReturnBench")
        private static var hasRun = false

        private weak var reader: ReaderModel?
        private var link: CADisplayLink?
        private var frames = 0
        private var dropped = 0
        private var lastFrame: CFTimeInterval?
        private var tapped: CFTimeInterval = 0
        private var restedAfter: Double?

        private var revealsTwice = false

        static func startIfAsked(_ reader: ReaderModel) {
            let mode = UserDefaults.standard.string(forKey: "HBReturnBench")
            guard !hasRun, mode == "double" || UserDefaults.standard.bool(forKey: "HBReturnBench") else { return }
            hasRun = true
            let bench = ReturnBench()
            bench.reader = reader
            bench.revealsTwice = mode == "double"
            Task { await bench.run() }
        }

        private func run() async {
            try? await Task.sleep(for: .seconds(2))
            guard let reader, reader.chapterCount > 13 else {
                Self.logger.info("Return bench: needs a book of 14 chapters or more")
                return
            }
            let chapter = min(20, reader.chapterCount / 2)
            guard let last = try? await reader.texts.sentenceRange(chapter: chapter, containing: Int.max),
                let middle = try? await reader.texts.sentenceRange(chapter: chapter, containing: last.upperBound / 2),
                let first = try? await reader.texts.sentenceRange(chapter: chapter, containing: 0)
            else { return }
            let length = last.upperBound
            let turn = reader.appearance.pageTurn.rawValue
            let before = TextPosition(chapterIndex: chapter - 6, utf16Offset: 0)
            let after = TextPosition(chapterIndex: chapter + 6, utf16Offset: 0)
            // The sentence in the middle of its chapter, then at its start and at its end
            // (where the scrolling text has room only across the join with the chapter the
            // return comes from).
            let cases: [(String, Range<Int>, TextPosition)] = [
                ("near", middle, TextPosition(chapterIndex: chapter, utf16Offset: min(middle.upperBound + 350, length))),
                ("far in chapter", middle, TextPosition(chapterIndex: chapter, utf16Offset: 0)),
                ("from 6 chapters before", middle, before),
                ("from 6 chapters after", middle, after),
                ("to its chapter's start from 6 chapters before", first, before),
                ("to its chapter's start from 6 chapters after", first, after),
                ("to its chapter's end from 6 chapters after", last, after),
                ("to its chapter's end from 6 chapters before", last, before),
            ]
            for (name, range, place) in cases {
                let mark = ListeningMark(chapterIndex: chapter, utf16Range: range, isActive: false)
                // The user's move first, so the paused sentence moving does not move the text
                // (read-along follows a paused sentence that moves, decision 64); the jump's
                // rest leaves it detached, the sentence off screen (decision 73).
                reader.readAlong.userMoved()
                reader.listeningChanged(to: mark)
                reader.jump(to: place, mark: nil)
                try? await Task.sleep(for: .seconds(1.5))
                let offScreen = !reader.listeningOnScreen
                let glidesBefore = ScrollReaderController.glideCount
                measure()
                reader.returnToListening()
                if revealsTwice {
                    try? await Task.sleep(for: .milliseconds(30))
                    reader.returnToListening()
                }
                try? await Task.sleep(for: .seconds(0.8))
                var report = finish()
                if revealsTwice { report += ", \(ScrollReaderController.glideCount - glidesBefore) glides" }
                try? await Task.sleep(for: .seconds(0.4))
                let shown = reader.surface?.isShowing(mark) == true
                Self.logger.info(
                    """
                    Return bench (\(turn, privacy: .public)) \(name, privacy: .public): sentence \(chapter):\(range.lowerBound) of \(length), \
                    from \(place.chapterIndex):\(place.utf16Offset), button shown before \(offScreen), \(report, privacy: .public), \
                    sentence on screen after \(shown)
                    """)
            }
            Self.logger.info("Return bench (\(turn, privacy: .public)): done")
        }

        // MARK: - Frames

        private func measure() {
            frames = 0
            dropped = 0
            lastFrame = nil
            restedAfter = nil
            tapped = CACurrentMediaTime()
            let link = CADisplayLink(target: self, selector: #selector(frame))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func frame(_ link: CADisplayLink) {
            let interval = link.targetTimestamp - link.timestamp
            if let lastFrame, interval > 0 {
                dropped += max(Int(((link.timestamp - lastFrame) / interval).rounded()) - 1, 0)
            }
            lastFrame = link.timestamp
            frames += 1
            if restedAfter == nil, isAtRest { restedAfter = (CACurrentMediaTime() - tapped) * 1000 }
        }

        /// The surface's own move is over (the glide, a follow's animation, a page's turn).
        private var isAtRest: Bool {
            switch reader?.surface {
            case let scroll as ScrollReaderController: scroll.isAtRest && scroll.target == nil
            case let paged as PagedReaderController: !paged.isAnimatingTurn && paged.waiting == nil
            default: true
            }
        }

        private func finish() -> String {
            link?.invalidate()
            link = nil
            let rest = restedAfter.map { String(format: "at rest after %.0f ms", $0) } ?? "still moving"
            return "\(frames) frames, \(dropped) dropped, \(rest)"
        }
    }
#endif
