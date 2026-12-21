import CoreGraphics
import Foundation
import Listening
import ListeningCoordinator
import OSLog
import UIKit

// The player over the reader (requests-10): the reader's headphones open the full player at
// its compact height, which covers the lower part of the text. The player reports its sheet's
// frame (`setPlayerSheet`), and the surfaces end the readable band at its top while it covers
// part of the text (`SheetCover`, `ReaderSurfaceController.readableBand`), so read-along keeps
// the sentence above it (decision 64). Opening it from the headphones brings the sentence
// above the sheet once the sheet settles (`playerWillOpen`). Nothing moves the text when the
// sheet moves or goes: the next change of the sentence uses the new band.
extension ReaderModel {
    /// The reader's headphones are about to open the player (before the sheet is presented):
    /// a reveal of the listening sentence is armed whenever this book is the one open for
    /// listening, playing or paused, wherever its sentence is (`PlayerReveal`). It is made
    /// once, when the sheet's frame has not changed for 150 ms, or after 0.6 s with no frame
    /// at all (`PlayerRevealTiming`); the sheet going, or the user moving the text before then
    /// (the compact sheet leaves the reader usable), drops it.
    func playerWillOpen() {
        // The coordinator's own state, not the mirror: the headphones may have just opened
        // this book (`openForReader`), C5.
        let isOpenHere = app.services.coordinator.snapshot.book?.bookID == bookID
        guard phase == .reading, PlayerReveal.wanted(isOpenHere: isOpenHere, hasSentence: listening != nil) else {
            #if DEBUG
                let why =
                    phase != .reading ? "not reading"
                    : listening == nil ? "no listening sentence" : "another book or none open for listening"
                Self.logger.info("Player reveal: skipped (\(why, privacy: .public))")
            #endif
            return
        }
        #if DEBUG
            Self.logger.info("Player reveal: armed (\(self.isPlayingHere ? "heard" : "paused", privacy: .public))")
        #endif
        runPlayerReveal(playerReveal.arm(), why: "fallback")
    }

    /// The reader's player sheet's frame on screen, in window points, as it comes, moves and
    /// settles; nil once it is gone. Stored for the surfaces' readable band (not observed:
    /// no view renders for it); 回到朗读位置's state follows, and so does where the open book
    /// with no listening position sits once the sheet settles (`playStartMayHaveMoved`, decision
    /// 118: the player shows where its Play will start). While a reveal is armed, each frame
    /// starts the settle again.
    func setPlayerSheet(_ frame: CGRect?) {
        let previous = playerSheetFrame
        if frame != previous {
            playerSheetFrame = frame
            surface?.playerSheetMoved()
            updateListeningOnScreen()
            playStartMayHaveMoved()
            #if DEBUG
                logPlayerSheet(frame)
            #endif
        }
        #if DEBUG
            if frame == nil, playerReveal.isArmed { Self.logger.info("Player reveal: disarmed (the sheet went)") }
        #endif
        runPlayerReveal(playerReveal.sheetReported(frame, previous: previous), why: "settled")
    }

    /// The armed reveal is not made (the sheet went, or the user moved the text first).
    func disarmPlayerReveal(because why: StaticString) {
        #if DEBUG
            if playerReveal.isArmed {
                Self.logger.info("Player reveal: disarmed (\(why.description, privacy: .public))")
            }
        #endif
        runPlayerReveal(playerReveal.disarm(), why: why)
    }

    /// Runs what the reveal's timing asks of its one wait: a new wait after which the reveal
    /// is made (in place of any), none, or the one there is left alone.
    private func runPlayerReveal(_ step: PlayerRevealTiming.Step, why: StaticString) {
        switch step {
        case .keep:
            return
        case .cancel:
            playerRevealTask?.cancel()
            playerRevealTask = nil
        case .wait(let delay):
            playerRevealTask?.cancel()
            playerRevealTask = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.revealForPlayer(why)
            }
        }
    }

    /// The armed reveal, once: the sentence comes above the sheet (an explicit reveal in the
    /// band above it: a sentence between the band's top and the line stays), and the text
    /// follows from then on.
    private func revealForPlayer(_ why: StaticString) {
        playerRevealTask = nil
        guard playerReveal.fire(), phase == .reading, let listening else { return }
        #if DEBUG
            Self.logger.info("Player reveal: fired (\(why.description, privacy: .public))")
        #endif
        revealListening(listening, as: .explicit)
    }

    #if DEBUG
        /// The sheet's frame and whether it counts for the readable band (points only).
        private func logPlayerSheet(_ frame: CGRect?) {
            guard let frame else {
                Self.logger.info("Player sheet: gone")
                return
            }
            let controller = surface as? any ReaderSurfaceController
            let band = controller?.readableBand
            let counts = controller.map { $0.playerSheetTop(over: $0.baseReadableBand) != nil } ?? false
            let bandText = band.map { "\(Int($0.lowerBound.rounded()))–\(Int($0.upperBound.rounded()))" } ?? "none"
            Self.logger.info(
                """
                Player sheet: top \(frame.minY, format: .fixed(precision: 1)), \
                frame \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))×\(Int(frame.height)), \
                \(counts ? "counts" : "does not count", privacy: .public), band \(bandText, privacy: .public)
                """)
        }

        /// `-NHFakeReaderSheet <top>` (Debug builds only): the simulator check of the reader's
        /// side of the player over the reader, without the player. Once per process, 3 s
        /// after the reader first comes to rest, the headphones' reveal is armed
        /// (`playerWillOpen`) and a sheet frame as the floating compact sheet's is reported,
        /// its top at `top` window points (its sides and bottom as `FloatingSheet` draws it on
        /// this device); 20 s later the sheet goes (`setPlayerSheet(nil)`). Nothing is drawn: the
        /// log (category Reader) shows the band, the reveal and each follow.
        func startFakePlayerSheetIfAsked() {
            guard !Self.hasFakedPlayerSheet else { return }
            let top = UserDefaults.standard.double(forKey: "NHFakeReaderSheet")
            guard top > 0 else { return }
            Self.hasFakedPlayerSheet = true
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let window = (self?.surface as? any ReaderSurfaceController)?.view.window else { return }
                let bounds = window.bounds
                let sheet = FloatingSheet.current(screen: bounds.size)
                let width = sheet.width(onScreen: bounds.width)
                let frame = CGRect(
                    x: (bounds.width - width) / 2, y: top, width: width, height: max(sheet.bottom - top, 0))
                Self.logger.info("Fake player sheet: opening")
                self?.playerWillOpen()
                self?.setPlayerSheet(frame)
                try? await Task.sleep(for: .seconds(20))
                Self.logger.info("Fake player sheet: closing")
                self?.setPlayerSheet(nil)
            }
        }

        private static var hasFakedPlayerSheet = false
    #endif
}
