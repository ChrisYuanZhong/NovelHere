#if DEBUG
    import Foundation
    import ListeningCoordinator
    import ListeningShared
    import OSLog
    import TTSPlanning
    import UIKit

    /// `-NHShowNotice <kind>` (DEBUG only; none of it is in a Release build): a UI-only
    /// preview of the Play First notice and status line, with no playback. Every screen that
    /// shows the notice (the full player, 听书, the reader's footer band) shows it for
    /// `SourceNotice.displaySeconds` each time it appears, as if just published, and the
    /// voice row shows "From download · Xiaoxiao 1.2×".
    ///
    /// Kinds: `startsAfterDownload`, `startsAfterDownloadVoice`, `downloadBypassed`,
    /// `downloadBypassedVoice`, `offline`, `outOfQuota`, and the Short-term Buffer's
    /// (requests-6 decision 51) `startsAfterBuffer`, `startsAfterBufferVoice`,
    /// `offlineBuffer`, `outOfQuotaBuffer`, whose status line is "From short-term buffer". `-NHShowNoticeHold 1` keeps the
    /// notice until Dismiss, as VoiceOver or Switch Control do (the simulator has neither).
    /// `-NHNoticeAXProbe list|invoke`: 3 s after a screen with the notice appears, walks the
    /// window's accessibility elements and logs each one that has custom actions (label and
    /// action names); with `invoke`, it also performs the "Play First" action of the element
    /// whose label holds the status line, as VoiceOver's actions rotor would (check 14a).
    /// Logged under the category NoticeDebug.
    enum NoticeDebug {
        nonisolated static let logger = Logger(subsystem: "com.chriszhong.NovelHere", category: "NoticeDebug")

        struct Preview {
            var notice: SourceNotice
            var source: PlayingSource
            var shownAt: Date?

            func isShowing(now: Date) -> Bool {
                guard let shownAt else { return false }
                return now.timeIntervalSince(shownAt) < SourceNotice.displaySeconds
            }
        }

        /// The download the preview names.
        static let label = FallbackAudioLabel(downloadID: DownloadID(rawValue: "debug-notice"), voiceName: "Xiaoxiao", speed: 1.2)
        /// The Short-term Buffer the buffer kinds name.
        static let bufferLabel = FallbackAudioLabel(origin: .buffer, voiceName: "zh-CN-XiaoxiaoNeural", speed: 1)

        /// The notice of a `-NHShowNotice` kind, nil for an unknown one.
        static func notice(kind: String, id: UInt64) -> SourceNotice? {
            let kinds: [String: SourceNotice.Kind] = [
                "startsAfterDownload": .startsAfterDownload(.speed),
                "startsAfterDownloadVoice": .startsAfterDownload(.voice),
                "downloadBypassed": .downloadBypassed(.speed),
                "downloadBypassedVoice": .downloadBypassed(.voice),
                "offline": .playingDownload(.offline),
                "outOfQuota": .playingDownload(.outOfQuota),
                "startsAfterBuffer": .startsAfterBuffer(.speed),
                "startsAfterBufferVoice": .startsAfterBuffer(.voice),
                "offlineBuffer": .playingBuffer(.offline),
                "outOfQuotaBuffer": .playingBuffer(.outOfQuota),
            ]
            return kinds[kind].map { SourceNotice(kind: $0, fallback: isBuffer(kind) ? bufferLabel : label, id: id) }
        }

        /// A buffer kind of `-NHShowNotice`.
        static func isBuffer(_ kind: String) -> Bool { kind.contains("Buffer") }

        /// The status line the preview shows with `kind`.
        static func source(kind: String) -> PlayingSource {
            isBuffer(kind) ? .buffer(bufferLabel) : .download(label)
        }

        static var forcesHold: Bool {
            UserDefaults.standard.bool(forKey: "NHShowNoticeHold")
        }

        /// `-NHNoticeAXProbe`: see the type's comment.
        @MainActor
        static func probeAccessibilityIfAsked() {
            guard let mode = UserDefaults.standard.string(forKey: "NHNoticeAXProbe") else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                let windows = UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .flatMap(\.windows)
                var found: [(label: String, actions: [UIAccessibilityCustomAction])] = []
                var visited = Set<ObjectIdentifier>()
                for window in windows { visit(window, depth: 0, visited: &visited, found: &found) }
                logger.info("AXProbe: \(found.count, privacy: .public) elements with custom actions")
                for element in found {
                    let names = element.actions.map(\.name).joined(separator: " | ")
                    logger.info("AXProbe: \(element.label, privacy: .public) -> \(names, privacy: .public)")
                }
                guard mode == "invoke" else { return }
                let line = String(localized: PlayerSourceLine.text(for: .download(label)))
                guard let target = found.first(where: { $0.label.contains(line) }),
                      let action = target.actions.first(where: { $0.name == String(localized: "Play First") })
                else {
                    logger.error("AXProbe: no element with the status line and a Play First action")
                    return
                }
                let handled: Bool
                if let handler = action.actionHandler {
                    handled = handler(action)
                } else if let target = action.target as? NSObject {
                    handled = target.perform(action.selector, with: action) != nil
                } else {
                    handled = false
                }
                logger.info("AXProbe: invoked Play First on \(target.label, privacy: .public): \(handled, privacy: .public)")
            }
        }

        @MainActor
        private static func visit(
            _ object: NSObject, depth: Int, visited: inout Set<ObjectIdentifier>,
            found: inout [(label: String, actions: [UIAccessibilityCustomAction])]
        ) {
            guard depth < 80, visited.insert(ObjectIdentifier(object)).inserted else { return }
            if let actions = object.accessibilityCustomActions, !actions.isEmpty {
                let label = [object.accessibilityLabel, object.accessibilityValue].compactMap(\.self).joined(separator: ", ")
                found.append((label, actions))
            }
            if let elements = object.accessibilityElements as? [NSObject] {
                for element in elements { visit(element, depth: depth + 1, visited: &visited, found: &found) }
            } else {
                let count = object.accessibilityElementCount()
                if count != NSNotFound, count > 0 {
                    for index in 0..<count {
                        if let element = object.accessibilityElement(at: index) as? NSObject {
                            visit(element, depth: depth + 1, visited: &visited, found: &found)
                        }
                    }
                }
            }
            if let view = object as? UIView {
                for subview in view.subviews { visit(subview, depth: depth + 1, visited: &visited, found: &found) }
            }
        }

        /// A screen that shows the notice appeared: the preview shows again from now, with a
        /// new id (announced once), and goes after `displaySeconds` unless held.
        @MainActor
        static func showPreviewIfAsked() {
            guard let kind = UserDefaults.standard.string(forKey: "NHShowNotice") else { return }
            let notices = PlaybackNotices.shared
            if let preview = notices.preview, preview.isShowing(now: .now) { return }
            let id = (notices.preview?.notice.id ?? 1_000) + 1
            guard let notice = notice(kind: kind, id: id) else {
                logger.error("-NHShowNotice: unknown kind \(kind, privacy: .public)")
                return
            }
            notices.preview = Preview(notice: notice, source: source(kind: kind), shownAt: .now)
            logger.info("Preview: \(kind, privacy: .public) id \(id, privacy: .public)")
            notices.update(notice: nil, expiredID: nil, source: nil, holds: notices.lastHolds)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(SourceNotice.displaySeconds))
                notices.update(notice: nil, expiredID: nil, source: nil, holds: notices.lastHolds)
                logger.info("Preview: snapshot time up, shown \(notices.shown != nil, privacy: .public)")
            }
        }
    }
#endif
