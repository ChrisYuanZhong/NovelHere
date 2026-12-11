import CoreModel
import Foundation
import Listening
import Storage
import SwiftUI

/// Play First / 优先播放 as a list (requests-6 decision 51): Current, Short-term Buffer and
/// Downloads in the order they are tried for each sentence, reordered by dragging; the
/// on-device voice is a fixed last row. The list is always in edit mode (nothing else on the
/// page is editable, and the sheet's toolbar already has Done); VoiceOver gets Move Up and
/// Move Down. Reset to Default shows while the order is not the default.
struct PlayFirstView: View {
    @Environment(AppModel.self) private var model
    @State private var pending = PendingChanges()

    var body: some View {
        let order = pending.setting(ListeningSettings.playFirstOrder, in: model) { $0.playFirstOrder }
        List {
            Section {
                ForEach(order.wrappedValue.sources, id: \.self) { source in
                    Text(PlayFirstText.name(of: source))
                        .accessibilityActions {
                            if PlayFirstRows.canMove(source, up: true, in: order.wrappedValue) {
                                Button("Move Up") { order.wrappedValue = order.wrappedValue.moving(source, up: true) }
                            }
                            if PlayFirstRows.canMove(source, up: false, in: order.wrappedValue) {
                                Button("Move Down") { order.wrappedValue = order.wrappedValue.moving(source, up: false) }
                            }
                        }
                }
                .onMove { offsets, destination in
                    order.wrappedValue = order.wrappedValue.moved(fromOffsets: offsets, toOffset: destination)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(PlaybackSource.allCases, id: \.self) { source in
                        Text(PlayFirstText.footer(of: source))
                    }
                    Text(PlayFirstText.general)
                }
            }
            Section {
                // Always last: not one of the sources the order moves.
                Text("On-Device Voice", comment: "Play First: the last row, the on-device voice that reads when no source can play.")
                    .foregroundStyle(.secondary)
                    .moveDisabled(true)
                    .deleteDisabled(true)
            }
            if PlayFirstRows.offersReset(order.wrappedValue) {
                Section {
                    Button("Reset to Default") { order.wrappedValue = .default }
                }
            }
        }
        .readableWidth()
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Play First")
        .saveFailureAlert($pending.failure)
    }
}

/// The list's pure rules (tested in `PlayFirstOrderViewTests`).
enum PlayFirstRows {
    /// `source` can go one place up (or down) in `order`.
    static func canMove(_ source: PlaybackSource, up: Bool, in order: PlayFirstOrder) -> Bool {
        order.moving(source, up: up) != order
    }

    /// Reset to Default shows while the order is another.
    static func offersReset(_ order: PlayFirstOrder) -> Bool {
        order != .default
    }
}
