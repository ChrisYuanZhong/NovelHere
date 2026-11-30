import BookLibrary
import CoreModel
import Listening
import ListeningShared
import Storage
import SwiftUI
import TTSPlanning

/// One download (design-3 §8.4): its bar with the first and last chapters and the listening
/// position, its status, voices, length, size, range, dates, characters and cellular choice,
/// and what can be done with it.
struct DownloadDetailView: View {
    let id: DownloadID
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var bar = DownloadBar.empty
    @State private var positionTitle: String?
    @State private var toDelete: DownloadRecord?
    @State private var toCancel: DownloadRecord?

    var body: some View {
        Group {
            if let record = model.downloads.record(id) {
                form(record)
            } else {
                ContentUnavailableView {
                    Label {
                        Text("No Downloads", comment: "The Downloads list is empty (design-3 §8.3).")
                    } icon: {
                        Image(systemName: "arrow.down.circle")
                    }
                }
            }
        }
        .navigationTitle(Text(verbatim: model.downloads.record(id)?.bookTitle ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.downloads.record(id) == nil) { _, gone in
            if gone { dismiss() }
        }
    }

    private func form(_ record: DownloadRecord) -> some View {
        Form {
            barSection(record)
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Status")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(DownloadText.stateLine(record))
                    if let moved = DownloadText.movedOnLine(record) {
                        Text(moved).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Status"))
                .accessibilityValue(Text(
                    [DownloadText.stateLine(record, spoken: true), DownloadText.movedOnLine(record)].compactMap(\.self)
                        .joined(separator: ", ")))
                if record.isUnfinished {
                    ProgressView(value: record.doneFraction)
                        .accessibilityLabel(Text("Status"))
                }
            }
            voicesSection(record)
            Section {
                row("Length", DownloadText.duration(record.listeningSeconds), comment: "Download detail: its stored listening time (design-3 §8.4).")
                row("Size", DownloadText.bytes(record.byteCount), comment: "")
                row("From", record.startChapterTitle, comment: "Download detail: the chapter the download starts in (design-3 §8.4).")
                row("To", record.endChapterTitle, comment: "Download detail: the chapter the download ends in (design-3 §8.4).")
                row("Made", record.createdAt.formatted(date: .abbreviated, time: .shortened), comment: "Download detail: when the download was started (design-3 §8.4).")
                if let finished = record.finishedAt {
                    row("Completed", finished.formatted(date: .abbreviated, time: .shortened), comment: "Download detail: when the download finished (design-3 §8.4).")
                }
                row("Characters Used", DownloadText.approximately(DownloadText.count(record.countedCharacters)), comment: "Download detail: the counted characters its requests used (design-3 §8.4).")
                LabeledContent {
                    Text(record.allowsCellular
                        ? String(localized: "On", comment: "Download detail, Cellular Data: the download may use cellular data.")
                        : String(localized: "Off"))
                } label: {
                    Text("Cellular Data", comment: "Download detail: whether the download may use cellular data (design-3 §8.4).")
                }
            } footer: {
                footer(record)
            }
            actions(record)
        }
        .deleteDownloadConfirmation($toDelete)
        .cancelDownloadConfirmation($toCancel)
    }

    private func barSection(_ record: DownloadRecord) -> some View {
        Section {
            VStack(spacing: 6) {
                DownloadRecordBar(record: record, height: 10, showsPosition: true) { bar = $0 }
                HStack(alignment: .firstTextBaseline) {
                    Text(record.startChapterTitle)
                    Spacer(minLength: 12)
                    Text(record.endChapterTitle)
                        .multilineTextAlignment(.trailing)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(DownloadText.barLabel()))
            .accessibilityValue(Text(DownloadText.barValue(record, positionTitle: positionTitle, parts: bar.parts)))
            .task(id: record.bookID) { positionTitle = await listeningChapterTitle(record.bookID) }
        }
    }

    private func voicesSection(_ record: DownloadRecord) -> some View {
        Section {
            ForEach(Array(record.voices.enumerated()), id: \.offset) { index, voice in
                VStack(alignment: .leading, spacing: 2) {
                    Text(voice.displayName + " · " + DownloadText.speed(record.speed))
                    Text(DownloadText.duration(voice.listeningSeconds))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if index > 0, let reason = DownloadText.voiceReason(voice.reason, previous: record.voices[index - 1].displayName) {
                        Text(reason)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if voice.isEditedSince {
                        Text(DownloadText.editedSince())
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text("Voices", comment: "Download detail: the voices the download was made with, the starting one first (design-3 §8.4).")
        } footer: {
            if let note = DownloadText.note(record) {
                Text(note)
            }
        }
    }

    @ViewBuilder
    private func footer(_ record: DownloadRecord) -> some View {
        // The status already says when parts changed or are missing.
        if record.usesOnDeviceVoiceForSome {
            Text(DownloadText.onDeviceForSome())
        }
    }

    @ViewBuilder
    private func actions(_ record: DownloadRecord) -> some View {
        Section {
            if record.isUnfinished {
                if record.state == .paused {
                    Button {
                        model.downloads.resume(record.id)
                    } label: {
                        Text("Resume Download", comment: "Resume a paused download; it goes to the back of the queue (design-3 §2, §8.3).")
                    }
                } else {
                    Button {
                        model.downloads.pause(record.id)
                    } label: {
                        Text("Pause Download", comment: "Pause a running or waiting download (design-3 §2, §8.3).")
                    }
                }
            }
            if record.offersKeepDownloadingInBackground {
                KeepInBackgroundButton()
            }
            if let candidate = record.continueCandidate {
                Button {
                    model.downloads.continueDownload(record.id, with: candidate.configID)
                } label: {
                    Text(DownloadText.continueWith(candidate.displayName))
                }
            }
            if record.activity == .queued {
                Button {
                    model.downloads.downloadNext(record.id)
                } label: {
                    Text("Download Next", comment: "Move a waiting download right behind the running one; nothing is interrupted (design-3 §8.3).")
                }
            }
            if record.state == .finished && record.holes != nil {
                Button {
                    model.downloads.downloadMissingParts(record.id)
                } label: {
                    Text("Download Missing Parts", comment: "A finished download with parts changed or missing: download them (design-3 §4.5).")
                }
            }
            if record.isUnfinished {
                Button(role: .destructive) {
                    toCancel = record
                } label: {
                    Text("Cancel Download…", comment: "Cancel an unfinished download; the confirmation offers to keep what is downloaded (design-3 §7.5).")
                }
            } else {
                Button(role: .destructive) {
                    toDelete = record
                } label: {
                    Text("Delete Download…", comment: "Delete a finished download, after a confirmation (design-3 §7.5).")
                }
            }
        }
    }

    private func row(_ title: LocalizedStringResource, _ value: String, comment: StaticString) -> some View {
        LabeledContent {
            Text(value)
                .multilineTextAlignment(.trailing)
        } label: {
            Text(title)
        }
    }

    /// The chapter of the book's listening position, for the bar's VoiceOver value.
    private func listeningChapterTitle(_ bookID: String) async -> String? {
        #if DEBUG
            if DownloadsDebug.showsStates { return "第二十章" }
        #endif
        var positions = model.services.positions().makeAsyncIterator()
        guard let position = await positions.next()?[bookID]?.listening?.position,
              let outline = try? await model.services.library.outline(bookID: bookID),
              position.chapterIndex < outline.chapters.count
        else { return nil }
        let title = outline.chapters[position.chapterIndex].title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? String(localized: "Chapter \(position.chapterIndex + 1)") : title
    }
}
