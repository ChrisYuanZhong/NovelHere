import SwiftUI

/// Microsoft Azure's setup (design-2 §7): three pages, Region and Key → Voice (with
/// Advanced) → Name, pushed from Add Voice's provider list, in Settings or on the first-run
/// screen; the presenter's `finish` closure (`AzureSetupModel(finish:)`) says what happens
/// after Add. All of its state is the model's, which the presenter owns, so going back and
/// forth keeps what was typed until the setup closes.
struct AzureVoiceSetupView: View {
    let setup: AzureSetupModel

    var body: some View {
        AzureRegionKeyPage(setup: setup)
    }
}
