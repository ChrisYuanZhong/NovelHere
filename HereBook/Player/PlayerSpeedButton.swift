import Listening
import ListeningContracts
import ListeningCoordinator
import SwiftUI

/// The full player's speed button (design.md §2.2): the gauge and the speed ("1.35×"). It
/// opens `PlayerSpeedPopover` as a popover, not a second sheet over the full player's sheet,
/// except at accessibility text sizes, where a popover beside the button has too little
/// room for the slider and its text (review, 2026-11-30): there it is a sheet. While a drag
/// or a run of VoiceOver steps is under way it shows the value not
/// committed yet; otherwise the speed as stored, which Siri and the lock screen change too.
struct PlayerSpeedButton: View {
    @Environment(AppModel.self) private var model
    @State private var isPresented = false
    @State private var editor: PlayerSpeedEditor?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let shown = editor?.pump.shown ?? model.nowPlaying.rate
        Button {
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
                PlayerSpeedPopover(editor: editor)
                    .presentationCompactAdaptation(dynamicTypeSize.isAccessibilitySize ? .sheet : .popover)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
        .onAppear(perform: makeEditor)
        .onChange(of: model.nowPlaying.rate) { _, rate in editor?.pump.adopt(rate) }
    }

    /// One editor for the button's life: the commit goes to the coordinator, which takes it
    /// as a release (design-2 §1.4) and the facade saves it as the setting.
    private func makeEditor() {
        guard editor == nil else { return }
        let services = model.services
        editor = PlayerSpeedEditor(rate: model.nowPlaying.rate) { rate in
            Task { await services.coordinator.setRate(rate) }
        }
    }
}
