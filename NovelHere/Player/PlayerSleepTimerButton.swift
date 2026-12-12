import SwiftUI

/// The full player's sleep timer button (PLAN 6.9; the coordinator fades out). Its label
/// shows what is left while a timer runs. A tap opens `PlayerSleepTimerPopover` as a small
/// popover, as Speed opens its own; at accessibility text sizes it is a sheet, where a
/// popover beside the button has too little room for the slider.
struct PlayerSleepTimerButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            PlayerSleepTimerLabel(status: model.playing.sleepTimer)
        }
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            PlayerSleepTimerPopover()
                .withAppEnvironment(model)
                .presentationCompactAdaptation(dynamicTypeSize.isAccessibilitySize ? .sheet : .popover)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}
