import AudioStore
import CoreModel
import Listening
import ListeningContracts
import ListeningCoordinator
import ListeningShared
import SwiftUI

/// The full player's speed button (design.md §2.2; requests-6 decisions 49, 50): the gauge
/// and the speed of the voice playing now, or of the current voice while paused ("1.35×").
/// It opens `PlayerSpeedPopover` as a popover, not a second sheet over the full player's
/// sheet, except at accessibility text sizes, where a popover beside the button has too
/// little room for the slider and its text (review, 2026-11-30): there it is a sheet. While
/// a drag or a run of VoiceOver steps is under way it shows the value not committed yet;
/// otherwise the voice's speed as stored, which Siri and the lock screen change too.
///
/// The popover sets the speed of the voice it opened on. When it closes (a tap outside, or
/// the sheet dismissed):
/// - at the speed it opened with, after other speeds were tried, this book's short-term
///   audio of that voice bought at the tried speeds while it was open goes without a
///   question (decision 57);
/// - at another speed, when this book has short-term audio of that voice at other speeds
///   (the tried ones among them), a small question anchored to the button asks whether to
///   clear it, ahead of and behind the place (decision 50).
/// Downloads are never touched. The on-device voice keeps nothing, so it is never cleared.
struct PlayerSpeedButton: View {
    @Environment(AppModel.self) private var model
    @State private var isPresented = false
    @State private var editor: PlayerSpeedEditor?
    @State private var clearing: ClearQuestion?
    @State private var isAskingToClear = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// What the clear question offers to remove.
    struct ClearQuestion: Equatable {
        var bookID: String
        var configID: String
        var newSpeed: Double
        var bytes: Int64
    }

    /// The audio a popover session bought at speeds it tried and gave up (decision 57).
    struct TriedSpeeds: Equatable {
        var bookID: String
        var configID: String
        var speeds: Set<Double>
        /// The speed it closed at, which is kept.
        var currentSpeed: Double
        var since: Date
    }

    /// What follows the popover's close.
    enum CloseAction: Equatable {
        /// Back at the speed it opened with: the tried speeds' audio goes, unasked.
        case clearTried(TriedSpeeds)
        /// Another speed: the clear question, once the size is known.
        case ask(ClearQuestion)
    }

    var body: some View {
        let speed = model.playing.speed
        let shown = editor?.pump.shown ?? speed.rate
        Button {
            editor?.opened(voice: speed.voice, rate: speed.rate, support: speed.support)
            isPresented = true
        } label: {
            Label {
                Text(verbatim: PlayerFormat.rate(shown))
                    .monospacedDigit()
            } icon: {
                Image(systemName: "gauge.with.dots.needle.50percent")
            }
        }
        .accessibilityLabel(Text("Playback Speed"))
        .accessibilityValue(Text(verbatim: PlayerFormat.spokenRate(shown)))
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            if let editor {
                PlayerSpeedPopover(editor: editor, onClose: closed)
                    .withAppEnvironment(model)
                    .presentationCompactAdaptation(dynamicTypeSize.isAccessibilitySize ? .sheet : .popover)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
        // Anchored to the button, as the voice editor's discard question is to Back: on iOS
        // 26 and later a small popover beside it.
        .confirmationDialog(
            Text("Clear audio buffered at other speeds?"), isPresented: $isAskingToClear, titleVisibility: .visible,
            presenting: clearing
        ) { question in
            Button("Clear Buffered Audio", role: .destructive) {
                let services = model.services
                Task {
                    await services.clearBufferedAudioAtOtherSpeeds(
                        bookID: question.bookID, configID: question.configID, newSpeed: question.newSpeed)
                }
            }
            Button("Keep", role: .cancel) {}
        } message: { question in
            Text(Self.clearMessage(bytes: question.bytes))
        }
        .onAppear(perform: makeEditor)
        .onChange(of: speed) { _, speed in editor?.follow(speed) }
    }

    /// One editor for the button's life: the commit goes to the coordinator for the voice
    /// the popover opened on, which restarts the sentence (decision 50); the facade saves it
    /// as that voice's speed.
    private func makeEditor() {
        guard editor == nil else { return }
        let services = model.services
        editor = PlayerSpeedEditor(rate: model.playing.speed.rate) { rate, voice in
            Task { await services.coordinator.setRate(rate, for: voice) }
        }
    }

    /// The popover closed (its pending value committed first): the tried speeds' audio
    /// cleared, or the clear question when this book has audio of the voice at other
    /// speeds. Decided after the dismissal, so nothing is presented over a closing popover.
    private func closed() {
        guard let editor, let session = editor.closed() else { return }
        // The button shows the speed of the voice in use again.
        editor.follow(model.playing.speed)
        let bookID = model.playing.book?.bookID
        #if DEBUG
            if let bytes = UserDefaults.standard.string(forKey: "HBShowClearQuestion").flatMap(Int64.init) {
                // `-HBShowClearQuestion bytes`: the question as if that much were buffered.
                if case .cloud(let configID)? = session.voice, let bookID {
                    clearing = ClearQuestion(bookID: bookID, configID: configID, newSpeed: session.committed, bytes: bytes)
                    isAskingToClear = true
                }
                return
            }
        #endif
        let services = model.services
        switch Self.closeAction(after: session, bookID: bookID) {
        case .clearTried(let tried):
            Task {
                await services.clearTriedSpeedsAudio(
                    bookID: tried.bookID, configID: tried.configID, triedSpeeds: tried.speeds,
                    currentSpeed: tried.currentSpeed, since: tried.since)
            }
        case .ask(let question):
            Task {
                let amount = await services.bufferedAudioAtOtherSpeeds(
                    bookID: question.bookID, configID: question.configID, newSpeed: question.newSpeed)
                guard amount.byteCount > 0 else { return }
                var found = question
                found.bytes = amount.byteCount
                clearing = found
                isAskingToClear = true
            }
        case nil:
            break
        }
    }

    /// The question's message: how much, and that downloads stay.
    static func clearMessage(bytes: Int64) -> LocalizedStringResource {
        let size = ByteCountText.string(bytes)
        return LocalizedStringResource(
            "\(size) of this book, before and after where you are. Downloads aren't affected.",
            comment: "Speed popover's clear question: the size of this book's audio buffered at other speeds of the voice, such as “12.3 MB”.")
    }

    /// What the close of a popover session leads to (pure): nothing unless it set a cloud
    /// voice's speed while a book is open; back at the speed it opened with, the tried
    /// speeds' audio cleared when other speeds were committed; else the question.
    static func closeAction(after session: PlayerSpeedEditor.ClosedSession, bookID: String?) -> CloseAction? {
        guard case .cloud(let configID)? = session.voice, let bookID else { return nil }
        guard session.committed == session.rateAtOpen else {
            return .ask(ClearQuestion(bookID: bookID, configID: configID, newSpeed: session.committed, bytes: 0))
        }
        let tried = session.tried.subtracting([session.committed])
        guard !tried.isEmpty else { return nil }
        return .clearTried(TriedSpeeds(
            bookID: bookID, configID: configID, speeds: tried, currentSpeed: session.committed, since: session.openedAt))
    }
}
