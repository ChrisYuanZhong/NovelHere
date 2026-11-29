import Listening
import SwiftUI
import UniformTypeIdentifiers

/// The first-run screen (PLAN 10, 6.11): the app is fully usable with on-device voices, and
/// a cloud config can be imported right here. The root presents it; either way in ends
/// with `AppModel.dismissFirstRun()`, so it is a choice and not swiped away.
struct FirstRunView: View {
    @Environment(AppModel.self) private var model
    @State private var isPickingFile = false
    @State private var isPasting = false
    @State private var picked: ParsedConfigImport?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: "headphones")
                        .font(.system(size: 56))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Welcome to HereBook")
                        .font(.largeTitle.bold())
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Text("HereBook reads your books aloud. With a voice configuration for Microsoft Azure and your own key, natural cloud voices read; without one, the voices on this device do.")
                        .multilineTextAlignment(.center)
                    if let failure {
                        Label(failure, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                .padding()
                .padding(.top, 40)
            }
            .safeAreaInset(edge: .bottom) { choices }
            .navigationDestination(isPresented: $isPasting) {
                ConfigPasteView(isSheetRoot: false, onDone: model.dismissFirstRun, onCancel: backToStart)
            }
            .navigationDestination(item: $picked) { picked in
                ConfigImportConfirmationView(
                    preview: picked.preview, isSheetRoot: false, onDone: model.dismissFirstRun, onCancel: backToStart)
            }
            .fileImporter(isPresented: $isPickingFile, allowedContentTypes: [.json], onCompletion: read)
        }
        .interactiveDismissDisabled()
    }

    private var choices: some View {
        VStack(spacing: 12) {
            ConfigImportMenu(pickFile: { isPickingFile = true }, paste: { isPasting = true }) {
                Text("Import a Voice Configuration")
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

    private func backToStart() {
        isPasting = false
        picked = nil
    }

    private func read(_ result: Result<URL, any Error>) {
        failure = nil
        do throws(ConfigImportFailure) {
            guard case .success(let url) = result else { throw .unreadableFile }
            picked = try model.services.previewConfigImport(pickedFile: url)
        } catch {
            failure = error.message
        }
    }
}
