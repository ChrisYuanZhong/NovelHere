import CoreModel
import Foundation
import Listening
import Storage
import SwiftUI

/// Play First / 优先播放 (owner, FINAL v4; C2): which audio plays first for a sentence, a
/// two-option picker with one footer line per option. The last section of Buffer & Offline,
/// and the whole of `PlayFirstSheet`, which the notice and the status line open.
struct PlayFirstSection: View {
    /// The "Play First" header; off in the sheet, whose title says it.
    var showsHeader = true
    @Environment(AppModel.self) private var model
    @State private var pending = PendingChanges()

    var body: some View {
        Section {
            Picker(selection: pending.setting(ListeningSettings.playFirst, in: model) { $0.playFirst }) {
                ForEach(PlayFirst.allCases, id: \.self) { option in
                    Text(PlayFirstText.name(of: option)).tag(option)
                }
            } label: {
                Text("Play First")
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } header: {
            if showsHeader {
                Text("Play First")
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(PlayFirst.allCases, id: \.self) { option in
                    Text(PlayFirstText.footer(of: option))
                }
            }
        }
        .saveFailureAlert($pending.failure)
    }
}

/// Play First's words.
enum PlayFirstText {
    /// The option's name. "Current" has its own key: the catalog's "Current" is the
    /// contents' 当前位置, and this one is 当前设置.
    static func name(of option: PlayFirst) -> LocalizedStringResource {
        switch option {
        case .current:
            LocalizedStringResource(
                "Play First: Current", defaultValue: "Current",
                comment: "Play First option (owner's word): the current voice and speed come first. zh-Hans 当前设置.")
        case .downloads:
            LocalizedStringResource(
                "Downloads",
                comment: "The Downloads feature and its list (also a Play First option).")
        }
    }

    /// One footer line per option.
    static func footer(of option: PlayFirst) -> LocalizedStringResource {
        switch option {
        case .current:
            LocalizedStringResource(
                "Current: your voice and speed, from stored audio or the cloud. When the cloud can't play, such as offline or out of free characters, a download plays, then the on-device voice.",
                comment: "Play First footer line for the Current option.")
        case .downloads:
            LocalizedStringResource(
                "Downloads: a download that has the sentence plays first, whatever voice or speed it was made with. This saves free characters.",
                comment: "Play First footer line for the Downloads option.")
        }
    }
}
