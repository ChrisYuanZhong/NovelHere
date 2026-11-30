import Listening
import ListeningContracts
import ListeningCoordinator
import SwiftUI

/// The listening speed (0.5x–2x). It is a synthesis setting: cloud audio is requested at it
/// (Azure's prosody rate) and on-device speech speaks at it. The speed is set on the
/// coordinator; the facade saves it, hands the scheduler configs at it and restarts the
/// sentence playing.
struct PlayerSpeedMenu: View {
    @Environment(AppModel.self) private var model

    /// The steps the lock screen offers too (`RemoteCommandConfiguration.supportedRates`,
    /// 0.5x to 2x), within what the coordinator plays.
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
