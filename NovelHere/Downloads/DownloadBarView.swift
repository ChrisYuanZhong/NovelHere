import Listening
import ListeningShared
import SwiftUI

/// A download's bar (design-3 §8.5, the owner's "gray line for the whole book, blue for the
/// downloaded part"): the whole book in gray, the downloaded parts in the accent blue (one
/// blue for every voice; the voices are listed as text), and, in the detail, the listening
/// position as a 2 pt mark. The caller gives it its accessibility label and value.
struct DownloadBarView: View {
    let bar: DownloadBar
    var height: CGFloat = 6
    var showsPosition = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Capsule().fill(.fill.tertiary)
                    ForEach(Array(bar.segments.enumerated()), id: \.offset) { _, segment in
                        Rectangle()
                            .fill(.tint)
                            .frame(width: max(width * segment.width, 1))
                            .offset(x: width * min(max(segment.lower, 0), 1))
                    }
                }
                .frame(width: width, height: height)
                .clipShape(Capsule())
                if showsPosition, let position = bar.position {
                    Rectangle()
                        .fill(.primary)
                        .frame(width: 2, height: height + 6)
                        .offset(x: min(max(width * position - 1, 0), width - 2))
                }
            }
            .frame(width: width, height: proxy.size.height)
        }
        .frame(height: showsPosition ? height + 6 : height)
    }
}

/// A record's bar, read from the facade (`downloadBar`) when the record changes, at most
/// twice a second (design-3 §8.5). Until the first read it shows the bar last read for the
/// download (`DownloadsModel.lastBar`), so a row coming back does not start gray.
struct DownloadRecordBar: View {
    let record: DownloadRecord
    var height: CGFloat = 6
    var showsPosition = false
    /// The bar as read, for the caller's accessibility value.
    var loaded: (DownloadBar) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @State private var bar: DownloadBar?
    @State private var lastRead: ContinuousClock.Instant?

    private static let interval = Duration.milliseconds(500)

    var body: some View {
        DownloadBarView(bar: bar ?? model.downloads.lastBar(of: record.id) ?? .empty, height: height, showsPosition: showsPosition)
            .task(id: record) {
                if bar == nil, let last = model.downloads.lastBar(of: record.id) { loaded(last) }
                if let lastRead {
                    let wait = Self.interval - (ContinuousClock.now - lastRead)
                    if wait > .zero { try? await Task.sleep(for: wait) }
                }
                guard !Task.isCancelled else { return }
                lastRead = .now
                let read = await Self.read(record, services: model.services)
                guard !Task.isCancelled else { return }
                bar = read
                model.downloads.keep(read, of: record.id)
                loaded(read)
            }
    }

    static func read(_ record: DownloadRecord, services: NovelHereServices) async -> DownloadBar {
        #if DEBUG
            if DownloadsDebug.showsStates { return DownloadsDebug.fakeBar(record) }
        #endif
        return await services.downloadBar(record.id)
    }
}
