import Listening
import SwiftUI
import TTSConfig

/// One server voice in 服务器语音 (PLAN 5.4): name, voice and region (a shape this build can't
/// use: voice and host), its state in plain words or what keeps it from being used, and its
/// switch.
struct ConfigRow: View {
    let config: ConfigSummary
    let hasCloudConsent: Bool
    @Binding var isEnabled: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(config.name)
                // Voice names and hosts are long single words: one line each, shortened in
                // the middle, rather than broken with a hyphen. At accessibility sizes one
                // line holds too little of them, so they wrap.
                ForEach(details, id: \.self) { detail in
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .minimumScaleFactor(0.8)
                        .truncationMode(.middle)
                }
                if let warning = config.warning {
                    // The sign is orange, the words in the label color: orange footnote text
                    // is too faint on the list's cell.
                    FailureLabel(text: warning)
                        .font(.footnote)
                } else if let status = config.statusText(hasCloudConsent: hasCloudConsent) {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Toggle("Use \(config.name)", isOn: $isEnabled)
                .labelsHidden()
        }
    }

    /// Azure: the voice's name (as the setup saved it beside the voice) and the region.
    /// OpenAI-compatible: "voice · model" unless that is the name, and the server. For a
    /// shape this build can't use, the voice and host as stored.
    private var details: [String] {
        if let server = config.openAICompatible, config.unsupportedReason == nil {
            // The default name is already "voice · model": not shown twice.
            let voice = AzureSetupText.joined(server.voiceDisplayName, server.model)
            return [voice == config.name ? nil : voice, OpenAICompatibleText.serverName(server.baseURL)].compactMap(\.self)
        }
        guard let azure = config.azure else { return [config.voice, config.host].compactMap(\.self) }
        return [
            AzureSetupText.voiceName(of: azure, catalog: nil), AzureSetupText.regionNameAndID(id: azure.region),
        ]
    }
}
