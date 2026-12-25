import BookLibrary
import Foundation
import PDFImport
import SwiftUI
import UIKit

/// A single, zero-based page preview. The importer owns recognition and caches this result.
struct OCRPreviewData: Sendable {
    let image: Data
    let text: String
    let pageIndex: Int
    let pageCount: Int
}

/// Lets readers check on-device recognition before committing to a scanned PDF import.
/// The parent owns dismissal, including cancellation after an interactive sheet dismissal.
struct OCRPreviewSheet: View {
    let title: String
    let load: @Sendable (String?, Int?) async throws -> OCRPreviewData
    let confirm: (String?) -> Void
    let importNativeOnly: (() -> Void)?
    let cancel: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.locale) private var locale
    @State private var languages: [String] = []
    @State private var language: String?
    @State private var requestedPage: Int?
    @State private var retryCount = 0
    @State private var preview: OCRPreviewData?
    @State private var loadedRequest: Request?
    @State private var isLoading = true
    @State private var failure: String?
    @State private var didConfirm = false

    private struct Request: Hashable {
        let language: String?
        let page: Int?
        let retry: Int
    }

    private var request: Request {
        Request(language: language, page: requestedPage, retry: retryCount)
    }

    private var hasCurrentPreview: Bool {
        preview != nil && loadedRequest == request && !isLoading && failure == nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(verbatim: title)
                        .font(.headline)
                    Group {
                        if importNativeOnly != nil {
                            Text("Some pages have no selectable text. Recognize those pages on your device, or import only the existing text if they’re pictures or blank. Recognition may make mistakes.")
                        } else {
                            Text("This PDF needs text recognition before it can be read or played. Recognition happens on your device and may make mistakes. Check a page before importing.")
                        }
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }

                Section {
                    Picker("Recognition Language", selection: $language) {
                        Text("Automatic").tag(String?.none)
                        ForEach(languages, id: \.self) { tag in
                            Text(verbatim: locale.localizedString(forIdentifier: tag) ?? tag)
                                .tag(Optional(tag))
                        }
                    }
                    .pickerStyle(.navigationLink)
                    .disabled(didConfirm)
                    .task {
                        let supported = await Self.recognitionLanguages()
                        languages = AppLanguageOrder().sorted(supported)
                    }
                }

                if let preview {
                    Section {
                        pageControls(preview)
                    }
                }

                Section("Preview") {
                    if isLoading || loadedRequest != request {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Recognizing this page…")
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .accessibilityElement(children: .combine)
                    } else if let failure {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Couldn't Preview This Page", systemImage: "exclamationmark.triangle")
                                .font(.headline)
                            Text(verbatim: failure)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Button("Try Again") { retryCount += 1 }
                                .buttonStyle(.bordered)
                        }
                        .padding(.vertical, 8)
                    } else if let preview {
                        previewContent(preview)
                    }
                }
            }
            .navigationTitle("Recognize Text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                        .disabled(didConfirm)
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 12) {
                    Button {
                        didConfirm = true
                        confirm(language)
                    } label: {
                        Text("Import with Text Recognition")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!hasCurrentPreview || didConfirm)
                    if let importNativeOnly {
                        Button("Import Existing Text Only") {
                            didConfirm = true
                            importNativeOnly()
                        }
                        .disabled(didConfirm || isLoading)
                    }
                }
                .padding()
                .background(.bar)
            }
        }
        .task(id: request) {
            await refresh(request)
        }
    }

    @concurrent
    private static func recognitionLanguages() async -> [String] {
        (try? PDFOCRSettings.supportedLanguages()) ?? []
    }

    private func pageControls(_ preview: OCRPreviewData) -> some View {
        let pageIndex = requestedPage ?? preview.pageIndex
        return HStack {
            Button {
                requestedPage = pageIndex - 1
            } label: {
                Label("Previous Page", systemImage: "chevron.left")
                    .labelStyle(.iconOnly)
            }
            .disabled(pageIndex <= 0 || isLoading || didConfirm)
            Spacer()
            Text("Page \(pageIndex + 1) of \(preview.pageCount)")
                .font(.subheadline)
                .monospacedDigit()
            Spacer()
            Button {
                requestedPage = pageIndex + 1
            } label: {
                Label("Next Page", systemImage: "chevron.right")
                    .labelStyle(.iconOnly)
            }
            .disabled(pageIndex + 1 >= preview.pageCount || isLoading || didConfirm)
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder
    private func previewContent(_ preview: OCRPreviewData) -> some View {
        if horizontalSizeClass == .regular {
            HStack(alignment: .top, spacing: 20) {
                pageImage(preview)
                    .frame(maxWidth: .infinity)
                recognizedText(preview)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(alignment: .leading, spacing: 20) {
                pageImage(preview)
                recognizedText(preview)
            }
        }
    }

    @ViewBuilder
    private func pageImage(_ preview: OCRPreviewData) -> some View {
        if let image = UIImage(data: preview.image) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 440)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Original scanned page")
        } else {
            Label("Page Image Unavailable", systemImage: "photo")
                .foregroundStyle(.secondary)
        }
    }

    private func recognizedText(_ preview: OCRPreviewData) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recognized Text")
                .font(.headline)
            if preview.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("No text was recognized on this page. Try another page or language.")
                    .foregroundStyle(.secondary)
            } else {
                Text(verbatim: preview.text)
                    .textSelection(.enabled)
            }
        }
    }

    @MainActor
    private func refresh(_ current: Request) async {
        isLoading = true
        failure = nil
        do {
            let result = try await load(current.language, current.page)
            try Task.checkCancellation()
            guard request == current else { return }
            preview = result
            loadedRequest = current
            isLoading = false
        } catch {
            guard !Task.isCancelled, request == current else { return }
            loadedRequest = current
            isLoading = false
            if case PDFOCRError.storage = error {
                failure = BookImportFailure.storage.message
                return
            }
            failure = String(localized: "This page could not be recognized. Try a different language or check the PDF.")
        }
    }
}
