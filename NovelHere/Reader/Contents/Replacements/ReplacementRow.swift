import SwiftUI
import TTSPlanning

/// One rule on the Replacements page (decision 121): what it finds, what it puts there (or
/// that it deletes), a mark for a regular expression, a warning when the library left the
/// rule out as too slow, and its switch. A tap on the words opens the editor; the switch
/// turns the rule on or off at once.
///
/// Two elements for VoiceOver: the rule (its label says what it does, with Move Up, Move
/// Down and Remove as actions) and its switch, under the same label.
struct ReplacementRow: View {
    let rule: ReplacementRule
    /// The library left the rule out of this book because it took too long.
    let isStalled: Bool
    @Binding var isEnabled: Bool
    let onEdit: () -> Void
    /// Nil when the rule is first or last in its section.
    let onMoveUp: (() -> Void)?
    let onMoveDown: (() -> Void)?
    let onRemove: () -> Void

    private var kind: ReplacementDraft.Kind { ReplacementDraft.Kind(rule.scope) }

    var body: some View {
        HStack(spacing: 12) {
            // Plain, so the row is two controls and not one button.
            Button(action: onEdit) {
                words
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: ReplacementText.label(rule)))
            .accessibilityValue(Text(verbatim: accessibilityValue))
            .accessibilityAddTraits(.isButton)
            .accessibilityActions {
                if let onMoveUp { Button("Move Up", action: onMoveUp) }
                if let onMoveDown { Button("Move Down", action: onMoveDown) }
                Button("Remove", action: onRemove)
            }
            .accessibilityIdentifier("replacement.rule")
            Toggle(isOn: $isEnabled) {
                Text(verbatim: ReplacementText.label(rule))
            }
            .labelsHidden()
            .accessibilityIdentifier("replacement.enabled")
        }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: ReplacementText.visible(rule.pattern))
                    .font(rule.isRegex ? .body.monospaced() : .body)
                    .foregroundStyle(rule.isEnabled ? .primary : .secondary)
                    .lineLimit(2)
                if rule.isRegex {
                    Text(verbatim: ".*")
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                }
            }
            Label {
                if rule.replacement.isEmpty {
                    Text(verbatim: ReplacementText.emptyReplacement(kind))
                        .italic()
                } else {
                    Text(verbatim: ReplacementText.visible(rule.replacement))
                        .font(rule.isRegex ? .subheadline.monospaced() : .subheadline)
                }
            } icon: {
                Image(systemName: kind == .text ? "arrow.turn.down.right" : "speaker.wave.2")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            if isStalled {
                FailureLabel(text: ReplacementText.tooSlowForBook)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var accessibilityValue: String {
        var parts: [String] = []
        if rule.isRegex { parts.append(String(localized: "Regular Expression")) }
        if isStalled { parts.append(ReplacementText.tooSlowForBook) }
        return parts.joined(separator: ", ")
    }
}
