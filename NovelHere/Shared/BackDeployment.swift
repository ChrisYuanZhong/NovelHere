import SwiftUI

// The app is built for iOS 27 and runs back to iOS 18.4. iOS 26's Liquid Glass and its new
// controls go through these helpers, each with what stands in for it before iOS 26: a
// material in place of glass, the bordered button styles, the older close and confirm
// buttons. Nothing here changes what iOS 26 and later show.

extension View {
    /// `glassEffect(_:in:)`, `.regular` (`interactive`: `.regular.interactive()`;
    /// `hidden`: `.identity`). Before iOS 26: a regular material in `shape`.
    @ViewBuilder
    func glassOrMaterial<S: Shape>(in shape: S, interactive: Bool = false, hidden: Bool = false) -> some View {
        if #available(iOS 26, *) {
            glassEffect(hidden ? .identity : interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background {
                if !hidden { shape.fill(.regularMaterial) }
            }
        }
    }

    /// `glassEffectTransition(.materialize)`; nothing before iOS 26.
    @ViewBuilder
    func glassMaterializes() -> some View {
        if #available(iOS 26, *) { glassEffectTransition(.materialize) } else { self }
    }

    /// `glassEffectID(_:in:)` with `.matchedGeometry` or `.materialize`; nothing before
    /// iOS 26.
    @ViewBuilder
    func glassID(_ id: String, in namespace: Namespace.ID, matchedGeometry: Bool) -> some View {
        if #available(iOS 26, *) {
            glassEffectID(id, in: namespace).glassEffectTransition(matchedGeometry ? .matchedGeometry : .materialize)
        } else {
            self
        }
    }

    /// `.buttonStyle(.glassProminent)`; `.borderedProminent` before iOS 26.
    @ViewBuilder
    func glassProminentButtonStyle() -> some View {
        if #available(iOS 26, *) { buttonStyle(.glassProminent) } else { buttonStyle(.borderedProminent) }
    }

    /// `.buttonStyle(.glass)`; `.bordered` before iOS 26.
    @ViewBuilder
    func glassButtonStyle() -> some View {
        if #available(iOS 26, *) { buttonStyle(.glass) } else { buttonStyle(.bordered) }
    }

    /// A button of a bar that has no background of its own (the reader's): the bar gives it
    /// its glass. Before iOS 26 the bar draws only the symbol, so it gets a material circle.
    @ViewBuilder
    func floatingBarButton() -> some View {
        if #available(iOS 26, *) { self } else { buttonStyle(FloatingBarButtonStyle()) }
    }

    /// `safeAreaBar(edge:)`; `safeAreaInset(edge:)` before iOS 26.
    @ViewBuilder
    func safeAreaBarOrInset<Content: View>(edge: VerticalEdge, @ViewBuilder content: () -> Content) -> some View {
        if #available(iOS 26, *) {
            safeAreaBar(edge: edge, content: content)
        } else {
            safeAreaInset(edge: edge, content: content)
        }
    }
}

/// A symbol in a material circle of the least size to tap (`floatingBarButton`), dimmed as
/// the system's bar buttons are while pressed or off.
private struct FloatingBarButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.iconOnly)
            .foregroundStyle(isEnabled ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            .opacity(configuration.isPressed ? 0.4 : 1)
            .frame(minWidth: 44, minHeight: 44)
            .glassOrMaterial(in: .circle)
            .contentShape(.circle)
    }
}

extension ToolbarContent {
    /// `sharedBackgroundVisibility(.hidden)`; before iOS 26 a bar item has no shared
    /// background to hide.
    @ToolbarContentBuilder
    func sharedBackgroundHidden() -> some ToolbarContent {
        if #available(iOS 26, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

/// `GlassEffectContainer`; the content alone before iOS 26.
struct GlassContainer<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// `Button(role: .close)`; an xmark button before iOS 26.
struct CloseButton: View {
    var action: () -> Void

    var body: some View {
        if #available(iOS 26, *) {
            Button(role: .close, action: action)
        } else {
            Button("Close", systemImage: "xmark", action: action)
        }
    }
}

/// `Button(_:systemImage:role: .confirm, action:)`; without the role before iOS 26.
struct ConfirmButton: View {
    var title: LocalizedStringKey
    var systemImage: String
    var action: () -> Void

    init(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        if #available(iOS 26, *) {
            Button(title, systemImage: systemImage, role: .confirm, action: action)
        } else {
            Button(title, systemImage: systemImage, action: action)
        }
    }
}

/// `Button(role: .cancel)` with the system's look; a Cancel button before iOS 26.
struct CancelButton: View {
    var action: () -> Void

    var body: some View {
        if #available(iOS 26, *) {
            Button(role: .cancel, action: action)
        } else {
            Button("Cancel", role: .cancel, action: action)
        }
    }
}

/// A slider whose fill grows from `neutralValue` (iOS 26); a plain slider before iOS 26.
struct NeutralSlider<Label: View, ValueLabel: View>: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var neutralValue: Double?
    @ViewBuilder var label: () -> Label
    @ViewBuilder var minimumValueLabel: () -> ValueLabel
    @ViewBuilder var maximumValueLabel: () -> ValueLabel
    var onEditingChanged: (Bool) -> Void

    var body: some View {
        if #available(iOS 26, *) {
            Slider(
                value: $value, in: range, neutralValue: neutralValue, label: label,
                minimumValueLabel: minimumValueLabel, maximumValueLabel: maximumValueLabel,
                onEditingChanged: onEditingChanged)
        } else {
            Slider(
                value: $value, in: range, label: label,
                minimumValueLabel: minimumValueLabel, maximumValueLabel: maximumValueLabel,
                onEditingChanged: onEditingChanged)
        }
    }
}

extension View {
    /// `navigationSubtitle(_:)`; before iOS 26 the bar has no subtitle.
    @ViewBuilder
    func navigationSubtitleIfAvailable(_ subtitle: Text) -> some View {
        if #available(iOS 26, *) { navigationSubtitle(subtitle) } else { self }
    }
}
