import Listening
import SwiftUI
import TTSConfig

/// The setup's region list (design-2 §7.2): a list rather than a `Picker`, so it can be
/// searched by name and id. Sections by geography in the table's order, regions
/// alphabetical with their id as secondary text, the region used last under Recent, and
/// "Other Region…" for an id the table doesn't have (global cloud only). Nothing is
/// preselected: a key works only in its own region.
struct AzureRegionList: View {
    @Bindable var setup: AzureSetupModel
    @Environment(\.dismiss) private var dismiss
    /// The search field's text, and what the list is narrowed to: its committed text
    /// (`onCommittedTextChange`).
    @State private var query = ""
    @State private var searchedQuery = ""
    @State private var otherID = ""
    /// Done was pressed on an id the field doesn't accept.
    @State private var otherIsInvalid = false
    @FocusState private var isTypingOther: Bool

    var body: some View {
        List {
            if searchedQuery.isEmpty, let recent = setup.recent {
                Section("Recent") {
                    row(recent)
                }
            }
            ForEach(AzureRegionSections.sections(matching: searchedQuery), id: \.geography) { section in
                Section(AzureSetupText.geographyName(section.geography)) {
                    ForEach(section.regions) { region in
                        row(.listed(region))
                    }
                }
            }
            Section {
                TextField("Region ID", text: $otherID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .focused($isTypingOther)
                    .submitLabel(.done)
                    .onSubmit(useOther)
                    .onChange(of: otherID) { otherIsInvalid = false }
            } header: {
                Text("Other Region…")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if otherIsInvalid {
                        FailureLabel(text: Self.invalidOther)
                    }
                    Text("Lowercase letters and digits, as the Azure portal shows it, for example eastasia.")
                }
            }
        }
        .searchable(text: $query)
        .onCommittedTextChange(of: query) { searchedQuery = $0 }
        .navigationTitle("Region")
        .onAppear {
            if case .other(let id) = setup.region { otherID = id }
        }
    }

    private func row(_ choice: AzureRegionChoice) -> some View {
        Button {
            setup.region = choice
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: AzureSetupText.regionName(choice))
                    Text(verbatim: choice.id)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if setup.region == choice {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(.rect)
        }
        .tint(.primary)
        .accessibilityAddTraits(setup.region == choice ? .isSelected : [])
    }

    /// The typed id, when it is one the field accepts (a listed id picks that region);
    /// capitals are taken as lowercase. Other text is said not to be a region ID.
    private func useOther() {
        let id = otherID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !id.isEmpty else { return }
        guard let choice = AzureSetupModel.choice(fromID: id) else {
            otherIsInvalid = true
            AccessibilityNotification.Announcement(Self.invalidOther).post()
            return
        }
        setup.region = choice
        dismiss()
    }

    private static var invalidOther: String {
        String(localized: "That isn't a region ID.", comment: "Azure setup, Other Region: Done was pressed on text that isn't a region ID (only lowercase letters and digits).")
    }
}

/// The region table in sections for the list, filtered by a search (pure).
enum AzureRegionSections {
    struct Section: Equatable {
        var geography: AzureRegion.Geography
        var regions: [AzureRegion]
    }

    /// The table's geographies in order, each with its regions alphabetical by name in the
    /// app's language; only regions whose name (in either language) or id contains `query`.
    static func sections(matching query: String) -> [Section] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return AzureRegion.Geography.allCases.compactMap { geography in
            let regions = AzureRegion.all
                .filter { $0.geography == geography && matches($0, query) }
                .sorted {
                    AzureSetupText.regionName($0).localizedStandardCompare(AzureSetupText.regionName($1)) == .orderedAscending
                }
            return regions.isEmpty ? nil : Section(geography: geography, regions: regions)
        }
    }

    private static func matches(_ region: AzureRegion, _ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        return [region.id, region.name, AzureSetupText.regionName(region)].contains {
            $0.localizedStandardContains(query)
        }
    }
}
