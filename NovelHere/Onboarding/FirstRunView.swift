import Listening
import SwiftUI

/// The first-run screen (PLAN 10, 6.11): the app is fully usable with on-device voices, and
/// a server voice can be added right here (design-2 §7.1, decision 96): Add Voice's sheet
/// asks which provider and runs its setup, and Add ends the first run. The root presents
/// it; either way in ends with `AppModel.dismissFirstRun()`, so it is a choice and not swiped
/// away.
struct FirstRunView: View {
    @Environment(AppModel.self) private var model
    @State private var isAddingVoice = false
    /// The headphones symbol's size, grown with the text size.
    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 56

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "headphones")
                        .font(.system(size: iconSize))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Welcome to NovelHere")
                        .font(.largeTitle.bold())
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Text("NovelHere reads your books aloud. With a server voice, from Microsoft Azure with your own key or from an OpenAI-compatible server, natural voices read; without one, the voices on this device do.")
                        .multilineTextAlignment(.center)
                }
                .padding()
                .padding(.top, 40)
            }
            .safeAreaBarOrInset(edge: .bottom) {
                // The two buttons go while Add Voice is up: its small sheet sits over them, and
                // their glass showed through the sheet's (Add a Server Voice as a blue blur);
                // where this screen is a card (an iPad) they stood just above the sheet's
                // grabber. They come back as the sheet goes.
                choices
                    .opacity(isAddingVoice ? 0 : 1)
                    .allowsHitTesting(!isAddingVoice)
                    .accessibilityHidden(isAddingVoice)
                    .animation(.default, value: isAddingVoice)
            }
            .sheet(isPresented: $isAddingVoice) {
                AddVoiceSheet(
                    onCancel: { isAddingVoice = false },
                    onAdded: {
                        isAddingVoice = false
                        model.dismissFirstRun()
                    })
                    .withAppEnvironment(model)
            }
        }
        .interactiveDismissDisabled()
    }

    private var choices: some View {
        VStack(spacing: 12) {
            Button {
                isAddingVoice = true
            } label: {
                Text("Add a Server Voice")
                    .frame(maxWidth: .infinity)
            }
            .glassProminentButtonStyle()
            Button(action: model.dismissFirstRun) {
                Text("Start with On-Device Voices")
                    .frame(maxWidth: .infinity)
            }
            .glassButtonStyle()
        }
        .controlSize(.large)
        .padding()
    }
}
