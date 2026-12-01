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
/// the sheet dismissed) after a change, and this book has short-term audio of that voice at
/// other speeds, a small question anchored to the button asks whether to clear it, ahead of
/// and behind the place; downloads are never touched. The on-device voice keeps nothing, so
/// it is never asked for.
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

    var body: some View {
        let shown = editor?.pump.shown ?? model.nowPlaying.rate
        Button {
            editor?.opened(voice: model.nowPlaying.speedVoice, rate: model.nowPlaying.rate)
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
        .onChange(of: model.nowPlaying.rate) { _, rate in editor?.pump.adopt(rate) }
        .onChange(of: model.nowPlaying.speedVoice) { _, _ in editor?.pump.adopt(model.nowPlaying.rate) }
    }

    /// One editor for the button's life: the commit goes to the coordinator for the voice
    /// the popover opened on, which restarts the sentence (decision 50); the facade saves it
    /// as that voice's speed.
    private func makeEditor() {
        guard editor == nil else { return }
        let services = model.services
        editor = PlayerSpeedEditor(rate: model.nowPlaying.rate) { rate, voice in
            Task { await services.coordinator.setRate(rate, for: voice) }
        }
    }

    /// The popover closed (its pending value committed first): the clear question, when
    /// the speed of a cloud voice changed and this book has audio of it at other speeds.
    /// Decided after the dismissal, so nothing is presented over a closing popover.
    private func closed() {
        #if DEBUG
            if let bytes = UserDefaults.standard.string(forKey: "HBShowClearQuestion").flatMap(Int64.init),
               let session = editor?.closed() {
                // `-HBShowClearQuestion bytes`: the question as if that much were buffered.
                if case .cloud(let configID)? = session.voice, let bookID = model.nowPlaying.book?.bookID {
                    clearing = ClearQuestion(bookID: bookID, configID: configID, newSpeed: session.committed, bytes: bytes)
                    isAskingToClear = true
                }
                return
            }
        #endif
        guard let editor, let session = editor.closed(), let question = Self.clearQuestionScope(
            voice: session.voice, rateAtOpen: session.rateAtOpen, committed: session.committed,
            bookID: model.nowPlaying.book?.bookID) else { return }
        let services = model.services
        Task {
            let amount = await services.bufferedAudioAtOtherSpeeds(
                bookID: question.bookID, configID: question.configID, newSpeed: question.newSpeed)
            guard amount.byteCount > 0 else { return }
            var found = question
            found.bytes = amount.byteCount
            clearing = found
            isAskingToClear = true
        }
    }

    /// The question's message: how much, and that downloads stay.
    static func clearMessage(bytes: Int64) -> LocalizedStringResource {
        let size = ByteCountText.string(bytes)
        return LocalizedStringResource(
            "\(size) of this book, before and after where you are. Downloads aren't affected.",
            comment: "Speed popover's clear question: the size of this book's audio buffered at other speeds of the voice, such as “12.3 MB”.")
    }

    /// Whether to look for audio to clear (pure): a cloud voice, a book open, and a speed
    /// other than the one the popover opened with.
    static func clearQuestionScope(
        voice: SpeedVoice?, rateAtOpen: Double, committed: Double, bookID: String?
    ) -> ClearQuestion? {
        guard case .cloud(let configID)? = voice, let bookID, committed != rateAtOpen else { return nil }
        return ClearQuestion(bookID: bookID, configID: configID, newSpeed: committed, bytes: 0)
    }
}
