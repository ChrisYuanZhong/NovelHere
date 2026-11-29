import Listening
import SwiftUI

/// One cloud config in 语音配置 (PLAN 5.4): name, voice and host, its state in plain words
/// or what keeps it from being used, and its switch.
struct ConfigRow: View {
    let config: ConfigSummary
    let hasCloudConsent: Bool
    @Binding var isEnabled: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(config.name)
                // Voice names and hosts are long single words: one line each, shortened in
                // the middle, rather than broken with a hyphen.
                ForEach([config.voice, config.host].compactMap(\.self), id: \.self) { detail in
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .truncationMode(.middle)
                }
                if let warning = config.warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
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
}
