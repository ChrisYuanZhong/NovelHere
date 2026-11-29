import Listening
import ListeningContracts
import ListeningCoordinator
import SwiftUI

/// The playback speed (PLAN 6.9: 0.5x–3x, changed at once, no re-synthesis). The speed is
/// set on the coordinator; the facade saves it as the setting.
struct PlayerSpeedMenu: View {
    @Environment(AppModel.self) private var model

    /// The steps the lock screen offers too (`RemoteCommandConfiguration.supportedRates`,
    /// 0.5x to 3x), within what the coordinator plays.
    static let rates = RemoteCommandConfiguration().supportedRates.filter { PlaybackRate.range.contains($0) }

    var body: some View {
        let rate = model.nowPlaying.rate
        Menu {
            Picker("Playback Speed", selection: selection) {
                ForEach(Self.rates, id: \.self) { rate in
                    Text(verbatim: PlayerFormat.rate(rate)).tag(rate)
                }
            }
        } label: {
            Label {
                Text(verbatim: PlayerFormat.rate(rate))
                    .monospacedDigit()
            } icon: {
                Image(systemName: "gauge.with.dots.needle.50percent")
            }
        }
        .accessibilityLabel(Text("Playback Speed"))
        .accessibilityValue(Text(verbatim: PlayerFormat.rate(rate)))
    }

    private var selection: Binding<Double> {
        Binding(
            get: { model.nowPlaying.rate },
            set: { rate in Task { await model.services.coordinator.setRate(rate) } })
    }
}
