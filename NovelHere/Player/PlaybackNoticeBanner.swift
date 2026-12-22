import Foundation
import ListeningCoordinator
import SwiftUI

/// The Play First notice (owner, FINAL v4; design-3 §8.9 as C7 adapts it): a small opaque
/// capsule with the text and a "Play First" button, after a voice or speed change that is
/// not heard at once, or when a download starts playing because the cloud can't.
///
/// It never blocks. Where it shows: the full player under the transport controls, 听书 under
/// the voice row, and the reader's footer band (s4-reader), each fed by
/// `playbackNoticeUpdates()` and showing `PlaybackNotices.shared.shown`. Reduce Motion gives
/// a fade. Under VoiceOver or Switch Control it gets a "Dismiss" button and stays until
/// dismissed (a control that goes after 6 s can't be reached in time; WCAG 2.2.1).
struct PlaybackNoticeBanner: View {
    /// The card's corners, its background's and its border's.
    static let cornerRadius: CGFloat = 22

    /// How far over and under each button takes touches, for 44 points in all: into the
    /// banner's padding and spacing, so it stays as compact as the small buttons make it.
    /// Dismiss, with no background, is shorter and centered in Play First's height.
    private static let playFirstReach: CGFloat = 9
    private static let dismissReach: CGFloat = 14

    let notice: SourceNotice
    /// Opens Play First (`PlayFirstSheet`).
    let onPlayFirst: () -> Void
    /// The Dismiss button, shown while the notice stays until dismissed.
    let onDismiss: () -> Void

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let holds = PlaybackNotices.holdsUntilDismissed(voiceOver: voiceOver, switchControl: switchControl)
        Group {
            // Two buttons go side by side under the text: over each other beside it, their
            // touch areas would overlap or the banner would grow.
            if dynamicTypeSize.isAccessibilitySize || holds {
                VStack(alignment: .leading, spacing: 10) {
                    message
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { buttons(holds: holds) }
                        // Room for both buttons' touch areas between them.
                        VStack(alignment: .leading, spacing: Self.playFirstReach + Self.dismissReach) {
                            buttons(holds: holds)
                        }
                    }
                }
            } else {
                HStack(spacing: 12) {
                    message
                    Spacer(minLength: 0)
                    buttons(holds: holds)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous).strokeBorder(.separator, lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
        .accessibilityElement(children: .contain)
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }

    private var message: some View {
        Label {
            Text(PlaybackNoticeText.text(for: notice))
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: PlaybackNoticeText.symbol(for: notice.kind))
                .foregroundStyle(.tint)
        }
        .font(.subheadline)
    }

    @ViewBuilder
    private func buttons(holds: Bool) -> some View {
        Button("Play First", action: onPlayFirst)
            .buttonStyle(.bordered)
            .controlSize(.small)
            // Around the button, whose style draws its background as tall as its label: a
            // touch on the button itself is the button's.
            .padding(.vertical, Self.playFirstReach)
            .contentShape(.rect)
            .onTapGesture(perform: onPlayFirst)
            .padding(.vertical, -Self.playFirstReach)
        if holds {
            Button(action: onDismiss) {
                Text("Dismiss")
                    .padding(.vertical, Self.dismissReach)
                    .contentShape(.rect)
                    .padding(.vertical, -Self.dismissReach)
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
        }
    }
}

/// The notice's words (design-3 §8.9's table as FINAL v4 keeps it; C7; requests-6 decision
/// 51's buffer notices) and its symbol.
enum PlaybackNoticeText {
    static func text(for notice: SourceNotice) -> LocalizedStringResource {
        let voice = PlayerFormat.voiceName(notice.fallback.voiceName)
        let speed = PlayerFormat.rate(notice.fallback.speed)
        switch notice.kind {
        case .startsAfterDownload(.speed):
            return LocalizedStringResource(
                "Your new speed starts after the downloaded part.",
                comment: "Notice after a speed change while Play First ranks Downloads above Current and a download covers what's next.")
        case .startsAfterDownload(.voice):
            return LocalizedStringResource(
                "Your new voice starts after the downloaded part.",
                comment: "Notice after a voice change while Play First ranks Downloads above Current and a download covers what's next.")
        case .downloadBypassed(.speed):
            return LocalizedStringResource(
                "Your download (\(voice) \(speed)) plays only offline now. Online uses your new speed.",
                comment: "Notice after a speed change online while Play First ranks Current above Downloads, when a download made with the earlier settings covers what's next: the download's voice and speed, such as “Xiaoxiao 1.2×”.")
        case .downloadBypassed(.voice):
            return LocalizedStringResource(
                "Your download (\(voice) \(speed)) plays only offline now. Online uses your new voice.",
                comment: "Notice after a voice change online while Play First ranks Current above Downloads, when a download made with the earlier settings covers what's next: the download's voice and speed, such as “Xiaoxiao 1.2×”.")
        case .playingDownload(.offline):
            return LocalizedStringResource(
                "Offline: playing your download (\(voice) \(speed)).",
                comment: "Notice when the cloud can't play for lack of internet and a download plays: the download's voice and speed, such as “Xiaoxiao 1.2×”.")
        case .playingDownload(.outOfQuota):
            return LocalizedStringResource(
                "Out of quota: playing your download (\(voice) \(speed)).",
                comment: "Notice when every cloud voice is out of quota and a download plays: the download's voice and speed, such as “Xiaoxiao 1.2×”.")
        case .startsAfterBuffer(.speed):
            return LocalizedStringResource(
                "Your new speed starts after the short-term buffer.",
                comment: "Notice after a speed change while Play First puts the short-term buffer above Current and it covers what's next.")
        case .startsAfterBuffer(.voice):
            return LocalizedStringResource(
                "Your new voice starts after the short-term buffer.",
                comment: "Notice after a voice change while Play First puts the short-term buffer above Current and it covers what's next.")
        case .playingBuffer(.offline):
            return LocalizedStringResource(
                "Offline: playing the short-term buffer (\(voice) \(speed)).",
                comment: "Notice when the cloud can't play for lack of internet and audio buffered earlier with another voice or speed plays: its voice and speed, such as “Xiaoxiao 1×”.")
        case .playingBuffer(.outOfQuota):
            return LocalizedStringResource(
                "Out of quota: playing the short-term buffer (\(voice) \(speed)).",
                comment: "Notice when every cloud voice is out of quota and audio buffered earlier with another voice or speed plays: its voice and speed, such as “Xiaoxiao 1×”.")
        }
    }

    static func symbol(for kind: SourceNotice.Kind) -> String {
        switch kind {
        case .startsAfterDownload, .downloadBypassed: "arrow.down.circle"
        case .startsAfterBuffer: "clock.arrow.circlepath"
        case .playingDownload(.offline), .playingBuffer(.offline): "wifi.slash"
        case .playingDownload(.outOfQuota), .playingBuffer(.outOfQuota): "exclamationmark.circle"
        }
    }
}
