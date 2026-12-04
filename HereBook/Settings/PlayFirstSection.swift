import CoreModel
import Foundation
import Listening
import Storage
import SwiftUI

/// Play First / 优先播放 (requests-6 decision 51): the row in Buffer & Offline that shows the
/// order ("Current, Short-term Buffer, Downloads") and opens `PlayFirstView`, where it is
/// reordered.
struct PlayFirstSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            NavigationLink {
                PlayFirstView()
            } label: {
                LabeledContent {
                    Text(PlayFirstText.summary(of: model.settings.playFirstOrder))
                        .multilineTextAlignment(.trailing)
                } label: {
                    Text("Play First")
                }
            }
        }
    }
}

/// Play First's words.
enum PlayFirstText {
    /// A source's name. "Current" has its own key: the catalog's "Current" is the
    /// contents' 当前位置, and this one is 当前设置.
    static func name(of source: PlaybackSource) -> LocalizedStringResource {
        switch source {
        case .current:
            LocalizedStringResource(
                "Play First: Current", defaultValue: "Current",
                comment: "Play First source (owner's word): the current voice at its speed. zh-Hans 当前设置.")
        case .buffer:
            LocalizedStringResource(
                "Short-term Buffer",
                comment: "Play First source: audio buffered earlier with another voice or speed. zh-Hans 短期缓冲.")
        case .downloads:
            LocalizedStringResource(
                "Downloads",
                comment: "The Downloads feature and its list (also a Play First source).")
        }
    }

    /// The order as the Buffer & Offline row shows it: "Current, Short-term Buffer,
    /// Downloads" / "当前设置、短期缓冲、离线下载".
    static func summary(of order: PlayFirstOrder) -> LocalizedStringResource {
        let names = order.sources.map { String(localized: name(of: $0)) }
        return LocalizedStringResource(
            "\(names[0]), \(names[1]), \(names[2])",
            comment: "Play First's order in one line, its three sources first to last, such as “Current, Short-term Buffer, Downloads”. zh-Hans separates them with 、.")
    }

    /// One footer line per source.
    static func footer(of source: PlaybackSource) -> LocalizedStringResource {
        switch source {
        case .current:
            LocalizedStringResource(
                "Current: your voice at its speed, from stored audio, a download made with them, or the server.",
                comment: "Play First footer line for the Current source.")
        case .buffer:
            LocalizedStringResource(
                "Short-term Buffer: audio buffered earlier with another voice or speed.",
                comment: "Play First footer line for the Short-term Buffer source.")
        case .downloads:
            LocalizedStringResource(
                "Downloads: downloads made with another voice or speed.",
                comment: "Play First footer line for the Downloads source.")
        }
    }

    /// The footer's last line: how the order is used.
    static let general = LocalizedStringResource(
        "For each sentence, the first source in this order that has it plays; when the server voice can't play, such as offline or out of free characters, the next one plays at once. The on-device voice reads what none of them has.",
        comment: "Play First footer: how the order is used.")
}
