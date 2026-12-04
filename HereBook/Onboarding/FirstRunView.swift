import Listening
import SwiftUI

/// The first-run screen (PLAN 10, 6.11): the app is fully usable with on-device voices, and
/// an Azure voice can be added right here (design-2 §7.1): its pages are pushed into this
/// screen's own stack, with the system Back, and Add ends the first run. The root presents
/// it; either way in ends with `AppModel.dismissFirstRun()`, so it is a choice and not swiped
/// away.
struct FirstRunView: View {
    @Environment(AppModel.self) private var model
    @State private var setup: AzureSetupModel?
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
                    Text("Welcome to HereBook")
                        .font(.largeTitle.bold())
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Text("HereBook reads your books aloud. With your own Microsoft Azure key, natural server voices read; without one, the voices on this device do.")
                        .multilineTextAlignment(.center)
                }
                .padding()
                .padding(.top, 40)
            }
            .safeAreaInset(edge: .bottom) { choices }
            .navigationDestination(isPresented: $isAddingVoice) {
                if let setup {
                    AzureVoiceSetupView(setup: setup)
                }
            }
            .onChange(of: isAddingVoice) { _, isAdding in
                // Back to this screen: the setup ends, and its key goes.
                if !isAdding {
                    setup?.close()
                    setup = nil
                }
            }
        }
        .interactiveDismissDisabled()
    }

    private var choices: some View {
        VStack(spacing: 12) {
            Button {
                setup = AzureSetupModel(finish: model.dismissFirstRun)
                isAddingVoice = true
            } label: {
                Text("Add an Azure Voice")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            Button(action: model.dismissFirstRun) {
                Text("Start with On-Device Voices")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
        }
        .controlSize(.large)
        .padding()
    }
}
