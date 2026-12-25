import Listening
import Storage
import SwiftUI

/// Play with Other Apps (decision 151), in Settings → Reading Aloud and in the full player:
/// the switch and, while it is on, Book Volume.
struct OtherAppsControls: View {
    let pending: PendingChanges
    var showsControlHelp = false
    @Environment(AppModel.self) private var model

    var body: some View {
        let isOn = pending.setting(ListeningSettings.playsWithOtherApps, in: model) { $0.playsWithOtherApps }
        // Book Volume makes its room instead of jumping in. (`Binding.animation` does nothing
        // for a binding made of closures, as this one is.)
        Toggle(isOn: Binding(
            get: { isOn.wrappedValue },
            set: { value in withAnimation { isOn.wrappedValue = value } })
        ) {
            Text("Play with Other Apps", comment: "Settings → Reading Aloud and the full player: the switch that lets the book play on while another app plays music, a video or a game (decision 151). Off by default.")
        }
        if isOn.wrappedValue {
            BookVolumeRow(volume: pending.setting(ListeningSettings.bookVolume, in: model) { $0.bookVolume })
            if showsControlHelp { BookControlHelp() }
        }
    }
}

struct BookControlHelp: View {
    var body: some View {
        Text("For a dedicated NovelHere button, open Control Center and tap +. Tap “Add a Control” and select the “Play or Pause Book” widget.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// How loud the book is beside the other app: louder or quieter than its own level, which is
/// the slider's middle. Heard while it is dragged.
struct BookVolumeRow: View {
    @Binding var volume: Double
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The grid a drag moves on, in decibels: the smallest change worth hearing.
    static let step = 0.5
    /// A drag this near the middle lands on it.
    static let detent = 1.0

    /// The value a raw slider position stands for.
    static func snapped(_ raw: Double) -> Double {
        let range = ListeningSettings.bookVolumeRange
        guard abs(raw) >= detent else { return 0 }
        return min(max((raw / step).rounded() * step, range.lowerBound), range.upperBound)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                LabeledContent {
                    Text(Self.text(volume)).monospacedDigit()
                } label: {
                    title
                }
                .accessibilityHidden(true)
                Button {
                    volume = 0
                } label: {
                    Label("Reset Book Volume", systemImage: "arrow.counterclockwise")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(volume == 0)
            }
            NeutralSlider(
                value: Binding(
                    get: { volume },
                    set: { raw in
                        let snapped = Self.snapped(raw)
                        if snapped != volume { volume = snapped }
                    }),
                range: ListeningSettings.bookVolumeRange,
                neutralValue: 0,
                label: { title },
                minimumValueLabel: {
                    if !dynamicTypeSize.isAccessibilitySize { Image(systemName: "speaker.wave.1.fill").accessibilityHidden(true) }
                },
                maximumValueLabel: {
                    if !dynamicTypeSize.isAccessibilitySize { Image(systemName: "speaker.wave.3.fill").accessibilityHidden(true) }
                },
                onEditingChanged: { _ in }
            )
            .accessibilityValue(Text(Self.text(volume)))
            .accessibilityAdjustableAction { direction in
                let range = ListeningSettings.bookVolumeRange
                switch direction {
                case .increment: volume = min(volume + Self.detent, range.upperBound)
                case .decrement: volume = max(volume - Self.detent, range.lowerBound)
                @unknown default: break
                }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: volume == 0) { _, isNormal in isNormal }
        }
    }

    private var title: Text {
        Text("Book Volume", comment: "Settings → Reading Aloud and the full player, under Play with Other Apps: how loud the book is compared with the other app (decision 151).")
    }

    /// "Normal", "+3 dB", "−4.5 dB".
    static func text(_ volume: Double) -> String {
        guard volume != 0 else {
            return String(localized: "Normal", comment: "Book Volume at the slider's middle: the book's own level (decision 151).")
        }
        let decibels = volume.formatted(.number.precision(.fractionLength(0...1)).sign(strategy: .always()))
        return String(localized: "\(decibels) dB", comment: "Book Volume louder or quieter than normal, in decibels, for example +3 dB (decision 151).")
    }
}
