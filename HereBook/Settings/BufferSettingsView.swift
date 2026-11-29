import Listening
import Storage
import SwiftUI
import TTSPlanning

/// 缓冲与离线 (PLAN 6.3): how far ahead audio is kept ready, what stays behind, Wi-Fi only
/// for downloads, and the size cap of audio that is not pinned.
///
/// The options do not say what they use of the monthly allowance ("每次定位约使用 x%"):
/// the facade does not price them yet.
struct BufferSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var pending = PendingChanges()

    /// Choices for the size cap; the plan gives only the default (500 MB, PLAN 6.3).
    private static let sizeCapOptions: [Int64] = [250_000_000, 500_000_000, 1_000_000_000, 2_000_000_000, 5_000_000_000]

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
                Text("Audio at normal speed kept after you have heard it. Keep Everything keeps all of it, building the audiobook as you listen.")
            }
            Section {
                Toggle(
                    "Download on Wi-Fi Only",
                    isOn: pending.setting(ListeningSettings.downloadsOnWiFiOnly, in: model) { $0.downloadsOnWiFiOnly })
            } footer: {
                Text("Buffering ahead of time waits for Wi-Fi. What you are about to hear is always fetched.")
            }
            Section {
                Picker("Storage Limit", selection: buffer.sizeCapBytes) {
                    ForEach(Self.including(shown.sizeCapBytes, in: Self.sizeCapOptions), id: \.self) { bytes in
                        Text(bytes.formatted(.byteCount(style: .file))).tag(bytes)
                    }
                }
            } footer: {
                Text("When stored audio grows past this, the audio played longest ago is removed. Audio you buffered ahead of time, or keep with Keep Everything, doesn't count.")
            }
        }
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
