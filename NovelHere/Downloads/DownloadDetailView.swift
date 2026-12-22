import BookLibrary
import CoreModel
import Listening
import ListeningShared
import Storage
import SwiftUI
import TTSPlanning
import UIKit

/// One download (design-3 §8.4): its bar with the first and last chapters and the listening
/// position, its status, voices, length, size, range, dates, characters and cellular choice,
/// and what can be done with it.
struct DownloadDetailView: View {
    let id: DownloadID
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var bar = DownloadBar.empty
    @State private var positionTitle: String?
    /// The book's untitled chapters, for their names ("Part N" as the contents number them).
    @State private var untitled: UntitledParts?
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
                if record.state == .active, case .waiting(let wait) = record.activity {
                    wayOut(of: wait)
                }
            }
            voicesSection(record)
            Section {
                row(Text("Length", comment: "Download detail: its stored listening time (design-3 §8.4)."), DownloadText.duration(record.listeningSeconds))
                row(Text("Size", comment: "Download detail: the size of its stored audio (design-3 §8.4)."), DownloadText.bytes(record.byteCount))
                row(Text("From", comment: "Download detail: the chapter the download starts in (design-3 §8.4)."), DownloadText.startChapter(record, untitled: untitled))
                row(Text("To", comment: "Download detail: the chapter the download ends in (design-3 §8.4)."), DownloadText.endChapter(record, untitled: untitled))
                row(Text("Made", comment: "Download detail: when the download was started (design-3 §8.4)."), record.createdAt.formatted(date: .abbreviated, time: .shortened))
                if let finished = record.finishedAt {
                    row(Text("Completed", comment: "Download detail: when the download finished (design-3 §8.4's \"Finished\"; that key is taken by a finished book)."), finished.formatted(date: .abbreviated, time: .shortened))
                }
                row(Text("Characters Used", comment: "Download detail: the counted characters its requests used (design-3 §8.4)."), DownloadText.approximately(DownloadText.count(record.countedCharacters)))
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
        .readableWidth()
    }

    /// Where a wait only the user can end is ended; nothing for the others.
    @ViewBuilder
    private func wayOut(of wait: DownloadWait) -> some View {
        switch wait {
        case .cellularDenied:
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        case .consentWithdrawn where model.cloudConsent == nil:
            NavigationLink("Privacy") { PrivacySettingsView() }
        // With the consent given, `.consentWithdrawn` is a download with no server voice left.
        case .consentWithdrawn, .rejected, .voiceRemoved:
            NavigationLink("Server Voices") { ConfigListView() }
        case .offline, .wifi, .unreliable, .rateLimited, .listeningFirst, .quota, .locked, .storage, .satellite,
             .replacements:
            EmptyView()
        }
    }

    private func barSection(_ record: DownloadRecord) -> some View {
        Section {
            VStack(spacing: 6) {
                DownloadRecordBar(record: record, height: 10, showsPosition: true) { bar = $0 }
                HStack(alignment: .firstTextBaseline) {
                    Text(DownloadText.startChapter(record, untitled: untitled))
                    Spacer(minLength: 12)
                    Text(DownloadText.endChapter(record, untitled: untitled))
                        .multilineTextAlignment(.trailing)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(DownloadText.barLabel()))
            .accessibilityValue(Text(DownloadText.barValue(record, positionTitle: positionTitle, parts: bar.parts, untitled: untitled)))
            .task(id: record.bookID) { await readChapterNames(record.bookID) }
        }
    }

    private func voicesSection(_ record: DownloadRecord) -> some View {
        Section {
            ForEach(Array(record.voices.enumerated()), id: \.offset) { index, voice in
                VStack(alignment: .leading, spacing: 2) {
                    Text(voice.displayName + " · " + PlayerFormat.rate(record.speed))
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
                DownloadPauseResumeButton(record: record)
                    .labelStyle(.titleOnly)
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
                // On the button, so that on an iPad the question points at it.
                .cancelDownloadConfirmation($toCancel)
            } else {
                Button(role: .destructive) {
                    toDelete = record
                } label: {
                    Text("Delete Download…", comment: "Delete a finished download, after a confirmation (design-3 §7.5).")
                }
                .deleteDownloadConfirmation($toDelete)
            }
        }
    }

    /// A detail and its value. The title is a `Text` made where its literal is, so its
    /// comment reaches the string catalog.
    private func row(_ title: Text, _ value: String) -> some View {
        LabeledContent {
            Text(value)
                .multilineTextAlignment(.trailing)
        } label: {
            title
        }
    }

    /// The book's untitled parts, for the chapters' names, and the chapter of its listening
    /// position, for the bar's VoiceOver value.
    private func readChapterNames(_ bookID: String) async {
        #if DEBUG
            if DownloadsDebug.showsStates {
                positionTitle = "第二十章"
                return
            }
        #endif
        guard let outline = try? await model.services.library.outline(bookID: bookID) else { return }
        let untitled = outline.untitledParts
        self.untitled = untitled
        var positions = model.services.positions().makeAsyncIterator()
        guard let position = await positions.next()?[bookID]?.listening?.position,
              position.chapterIndex < outline.chapters.count
        else { return }
        positionTitle = ChapterLabel.name(
            outline.chapters[position.chapterIndex].title, index: position.chapterIndex, parts: untitled)
    }
}
