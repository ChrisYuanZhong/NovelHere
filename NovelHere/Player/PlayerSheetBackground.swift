import SwiftUI
import UIKit

/// The player sheet's own background (decision 82, revised): the system background raised, as
/// a sheet's is, opaque, coming in as the layout goes from compact (the system's glass alone)
/// to large (`travel`).
///
/// The system's large sheet is its glass turned opaque, and over the reader's full-screen
/// cover it came out dark green (25, 33, 23 over the dark page; 37, 37, 40 over the library),
/// a known iOS 26 and later issue (FB23093425, no workaround from Apple); the system's
/// dimming there was green too. So the player paints this itself, and the pull's panel paints
/// the same, and the two meet with no step in color where the sheet takes the panel's place.
enum PlayerSheetBackground {
    static let color = Color(uiColor: UIColor { traits in
        UIColor.systemBackground.resolvedColor(with: traits.modifyingTraits { $0.userInterfaceLevel = .elevated })
    })
}

extension EnvironmentValues {
    /// How far the player's fills have gone from their look over the sheet's glass (0) to
    /// their look over `PlayerSheetBackground` (1): the layout's `travel`, or nil outside the
    /// player.
    ///
    /// The system gives a sheet's content a background material at its compact height and
    /// none at large, and a bordered button's fill and a `.fill` style are drawn differently
    /// over each (vibrant over glass, plain over the opaque background), so they changed in
    /// one frame where the sheet reached large or took the pull's panel's place. The fills
    /// that show it are drawn both ways and crossfaded by this instead.
    @Entry var playerFillBlend: CGFloat?
}

/// A shape filled with a `.fill` style both ways, over the sheet's glass and over its opaque
/// background, crossfaded by `playerFillBlend`; drawn once, as the environment has it, outside
/// the player.
struct PlayerBlendedFill<S: Shape, Style: ShapeStyle>: View {
    let shape: S
    let style: Style
    @Environment(\.playerFillBlend) private var blend

    var body: some View {
        if let blend {
            ZStack {
                shape.fill(style)
                    .environment(\.backgroundMaterial, .regular)
                    .opacity(1 - blend)
                shape.fill(style)
                    .environment(\.backgroundMaterial, nil)
                    .opacity(blend)
            }
        } else {
            shape.fill(style)
        }
    }
}

/// `.bordered`, with its fill crossfaded between its look over the sheet's glass and over the
/// sheet's opaque background by `playerFillBlend` (the label, the same both ways, is drawn
/// once). For the player's own buttons.
struct PlayerBorderedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration)
    }

    private struct Pill: View {
        let configuration: Configuration
        @Environment(\.playerFillBlend) private var blend
        @Environment(\.isEnabled) private var isEnabled

        /// The system's pill decides the size (its label laid out once, as `.bordered` lays
        /// it out); the label is drawn over it, the same text in the same place.
        var body: some View {
            let blend = blend ?? 0
            fill(material: .regular).opacity(1 - blend)
                .overlay { fill(material: nil).opacity(blend) }
                .overlay {
                    configuration.label
                        .foregroundStyle(isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                }
                .opacity(configuration.isPressed ? 0.6 : 1)
                .contentShape(TouchArea())
        }

        /// The system's bordered fill (its label kept for its size, not drawn).
        private func fill(material: Material?) -> some View {
            Button {} label: { configuration.label.hidden() }
                .buttonStyle(.bordered)
                .environment(\.backgroundMaterial, material)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// A symbol in one of the player's two pills, in a box that holds either pill's: Speed and
/// Sleep Timer are then equally tall whatever their symbols measure.
struct PlayerPillSymbol: View {
    static let speed = "gauge.with.dots.needle.50percent"
    static let sleepTimer = "moon.zzz"

    let name: String

    var body: some View {
        ZStack {
            Image(systemName: Self.speed).hidden()
            Image(systemName: Self.sleepTimer).hidden()
            Image(systemName: name)
        }
    }
}

extension AnyTransition {
    /// A word or an error that comes and goes in the players: it fades by itself, also under
    /// Reduce Motion, where nothing moves to make room for it.
    static var playerFade: AnyTransition { .opacity.animation(.default) }
}

/// A pill's touch area: at least 44 points tall, centered on it, as Apple's guidelines ask;
/// the pill itself is lower.
private nonisolated struct TouchArea: Shape {
    func path(in rect: CGRect) -> Path {
        Path(rect.insetBy(dx: 0, dy: min(0, (rect.height - 44) / 2)))
    }
}
