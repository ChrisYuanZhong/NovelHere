import CoreModel
import Listening
import Storage
import SwiftUI
import TTSPlanning

/// 缓冲与离线 (PLAN 6.3): how far ahead audio is kept ready, what stays behind, Wi-Fi only
/// for the ahead buffer (a download has its own Use Cellular Data switch), the size cap of
/// buffered audio outside downloads, and Play First (decision 51).
///
/// The words keep the short-term ahead buffer ("Buffer", 缓冲) apart from Downloads
/// (离线下载), as the owner asked (design-3 §1).
struct BufferSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var pending = PendingChanges()

    /// Choices for the size cap; the plan gives only the default (500 MB, PLAN 6.3).
    private static let sizeCapOptions: [Int64] = [250_000_000, 500_000_000, 1_000_000_000, 2_000_000_000, 5_000_000_000, BufferSettings.unlimitedStorage]

    var body: some View {
        let buffer = pending.setting(ListeningSettings.buffer, in: model) { $0.buffer }
        let shown = buffer.wrappedValue
        let aheadOptions = Self.including(shown.aheadMinutes, in: BufferSettings.aheadMinuteOptions)
        Form {
            Section {
                Picker("Buffer Ahead", selection: buffer.aheadMinutes) {
                    ForEach(aheadOptions, id: \.self) { minutes in
                        Text(durationText(seconds: minutes * 60)).tag(minutes)
                    }
                }
            } footer: {
                Text("Listening time at your current speed that is kept ready ahead of where you are. After a jump it fills up as you stay, so audio you skip isn't bought.")
            }
            Section {
                Picker("Keep Behind", selection: buffer.behind) {
                    ForEach(Self.including(shown.behind, in: Self.behindOptions), id: \.self) { option in
                        Text(option.text).tag(option)
                    }
                }
            } footer: {
                Text("Audio kept after you have heard it.")
            }
            Section {
                // The setting's key stays `downloadsOnWiFiOnly`, so the stored value carries over;
                // it governs only the short-term ahead buffer.
                Toggle(
                    "Buffer on Wi-Fi Only",
                    isOn: pending.setting(ListeningSettings.downloadsOnWiFiOnly, in: model) { $0.downloadsOnWiFiOnly })
            } footer: {
                Text("Audio buffered ahead waits for Wi-Fi. What you're about to hear is always fetched. Downloads have their own Use Cellular Data switch.")
            }
            Section {
                Picker("Storage Limit", selection: buffer.sizeCapBytes) {
                    ForEach(Self.including(shown.sizeCapBytes, in: Self.sizeCapOptions), id: \.self) { bytes in
                        if bytes == BufferSettings.unlimitedStorage {
                            Text("Unlimited").tag(bytes)
                        } else {
                            Text(ByteCountText.string(bytes)).tag(bytes)
                        }
                    }
                }
            } footer: {
                Text("This limit applies to Buffer Ahead and Keep Behind, even with Keep Everything selected. Downloads are excluded.")
            }
            PlayFirstSection()
        }
        .readableWidth()
        .navigationTitle("Buffer & Offline")
        .saveFailureAlert($pending.failure)
    }

    /// PLAN 6.3's choices for "向后保留".
    private static let behindOptions =
        BufferSettings.behindMinuteOptions.map(BufferSettings.Behind.audioMinutes) + [.chapter, .keepAll]

    /// The choices, and the stored value at the end should it be none of them (written by
    /// another version), so the picker never shows a blank.
    private static func including<Value: Equatable>(_ stored: Value, in options: [Value]) -> [Value] {
        options.contains(stored) ? options : options + [stored]
    }
}
