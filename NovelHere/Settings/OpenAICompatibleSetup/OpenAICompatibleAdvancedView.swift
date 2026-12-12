import CoreModel
import Listening
import SwiftUI
import TTSConfig

/// Advanced of an OpenAI-compatible voice (decision 96), for the setup's page 2 and the
/// voice editor: whether the server makes the speed, the two request sizes, the server's
/// limits (requests at once, requests per minute, monthly allowance), how long to wait for
/// an answer, and extra fields for the request; for a saved voice also its usage month's
/// first day and Calibrate Usage (`UsageSettingsSection`). Changes go to the setup's options
/// or the editor's draft, never straight to a saved voice.
struct OpenAICompatibleAdvancedView: View {
    @Binding var values: OpenAICompatibleOptionValues
    /// A saved voice (the editor): its usage settings, the day bound to the editor's draft
    /// (owner question 24). Nil in the setup.
    var usage: (configID: String, resetDay: Binding<Int>)?

    @State private var extraText = ""
    @State private var extraProblem: OpenAICompatibleOptionValues.ExtraFieldsProblem?
    @State private var allowanceText = ""
    @FocusState private var focusedField: Field?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private enum Field {
        case allowance
        case extra
    }

    var body: some View {
        Form {
            Section {
                Toggle("Server Changes Speed", isOn: $values.sendsSpeed)
            } footer: {
                Text("On: the speed is sent with each request and the server speaks at it. Off: the voice always speaks at 1×. Changing it makes new audio.")
            }

            sizeSections

            Section {
                Picker("Requests at Once", selection: $values.requestsAtOnce) {
                    ForEach(OpenAICompatibleOptionValues.requestsAtOnceChoices, id: \.self) { choice in
                        if let choice {
                            Text(verbatim: choice.formatted()).tag(choice)
                        } else {
                            Text("No Limit").tag(Int?.none)
                        }
                    }
                }
                StepperRow(
                    title: Text("Requests per Minute"), value: $values.requestsPerMinute,
                    in: RequestsPerMinuteSetting.range, step: 1, shown: values.requestsPerMinute.formatted())
            } header: {
                Text("Server Limits")
            } footer: {
                Text("A self-hosted server usually makes one answer at a time; more requests at once only wait in its queue.")
            }

            allowanceSection

            if let usage {
                UsageSettingsSection(configID: usage.configID, resetDay: usage.resetDay)
            }

            Section {
                Picker("Wait for an Answer", selection: $values.responseTimeoutSeconds) {
                    ForEach(timeoutChoices, id: \.self) { seconds in
                        Text(verbatim: OpenAICompatibleText.duration(seconds)).tag(seconds)
                    }
                }
            } footer: {
                Text("Many servers make the whole answer before they send any of it, so a long request takes a while. A request with no answer by then is tried again.")
            }

            extraSection
        }
        .readableWidth()
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focusedField = nil }
            }
        }
        .onAppear {
            extraText = OpenAICompatibleOptionValues.text(of: values.extraFields)
            allowanceText = values.monthlyAllowance.characters.map { $0.formatted() } ?? ""
        }
        .onChange(of: focusedField) { old, _ in
            if old == .allowance { commitAllowance() }
        }
        .onDisappear { commitAllowance() }
    }

    /// Later Requests on the 50-character grid, and the API's 4,096 at the top: the stepper
    /// would otherwise step down from 4,096 to 4,046.
    private var laterRequestSize: Binding<Int> {
        Binding(
            get: { values.laterRequestSize },
            set: { values.laterRequestSize = OpenAICompatibleOptionValues.laterRequestSize(snapping: $0) })
    }

    private var timeoutChoices: [TimeInterval] {
        let choices = OpenAICompatibleVoiceConfig.responseTimeoutChoices
        return choices.contains(values.responseTimeoutSeconds) ? choices : (choices + [values.responseTimeoutSeconds]).sorted()
    }

    @ViewBuilder
    private var sizeSections: some View {
        let later = values.laterRequestSize
        let firstTop = max(FirstRequestSize.range.lowerBound, min(FirstRequestSize.range.upperBound, later))
        Section {
            StepperRow(
                title: Text("First Request"),
                value: Binding(get: { min(values.firstRequestSize, firstTop) }, set: { values.firstRequestSize = $0 }),
                in: FirstRequestSize.range.lowerBound...firstTop, step: FirstRequestSize.step,
                shown: AzureAdvancedOptionsView.characters(min(values.firstRequestSize, firstTop)))
            StepperRow(
                title: Text("Later Requests"), value: laterRequestSize,
                in: OpenAICompatibleVoiceConfig.requestSizeRange, step: RequestSize.step,
                shown: AzureAdvancedOptionsView.characters(later))
        } header: {
            Text("Request Size")
        } footer: {
            Text("The first request after you press play or jump somewhere is small, so audio starts soon. Smaller later requests start sooner; larger ones make fewer requests.")
        }
    }

    private var allowanceSection: some View {
        Section {
            Toggle("Monthly Allowance", isOn: Binding(
                get: { values.monthlyAllowance != .none },
                set: { isOn in
                    values.monthlyAllowance = isOn ? .characters(ProviderLimitDefaults.monthlyAllowance) : .none
                    allowanceText = values.monthlyAllowance.characters.map { $0.formatted() } ?? ""
                }))
            if values.monthlyAllowance != .none {
                // Not LabeledContent: it gives the field's width first and cuts the label
                // short. The placeholder is the value an empty field goes back to. At
                // accessibility sizes the label takes the row, so the field goes under it.
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    Text("Characters per Month", comment: "OpenAI-compatible Advanced: the monthly allowance, a number of characters.")
                        .layoutPriority(1)
                        .accessibilityHidden(true)
                    TextField(
                        text: $allowanceText,
                        prompt: Text(verbatim: values.monthlyAllowance.characters?.formatted() ?? "")
                    ) {
                        Text("Characters per Month", comment: "OpenAI-compatible Advanced: the monthly allowance, a number of characters.")
                    }
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
                    .focused($focusedField, equals: .allowance)
                    .onSubmit(commitAllowance)
                }
            }
        } footer: {
            Text("For a paid service with a monthly limit.")
        }
    }

    private var extraSection: some View {
        Section {
            TextEditor(text: $extraText)
                .font(.callout.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .frame(minHeight: 88)
                .focused($focusedField, equals: .extra)
                .accessibilityLabel(Text("Extra Fields"))
                .onChange(of: extraText) { _, text in
                    let straight = OpenAICompatibleOptionValues.straightQuotes(text)
                    guard straight == text else {
                        extraText = straight
                        return
                    }
                    switch OpenAICompatibleOptionValues.extraFields(from: text) {
                    case .success(let fields):
                        extraProblem = nil
                        values.extraFields = fields
                    case .failure(let problem):
                        extraProblem = problem
                    }
                }
        } header: {
            Text("Extra Fields")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let extraProblem {
                    FailureLabel(text: Self.message(extraProblem))
                }
                Text(verbatim: String(localized: "A JSON object added to every request, for what the server takes beyond the standard API, such as {\"language\": \"English\"}. Changing it makes new audio.", comment: "OpenAI-compatible Advanced: the Extra Fields footer. Keep the JSON example as it is."))
            }
        }
    }

    private func commitAllowance() {
        guard values.monthlyAllowance != .none else { return }
        let digits = allowanceText.filter(\.isNumber)
        if let count = Int(digits), count > 0 {
            values.monthlyAllowance = .characters(count)
        }
        allowanceText = values.monthlyAllowance.characters.map { $0.formatted() } ?? ""
    }

    static func message(_ problem: OpenAICompatibleOptionValues.ExtraFieldsProblem) -> String {
        switch problem {
        case .notJSON:
            String(localized: "This isn't JSON yet. The last fields that were valid are kept.", comment: "OpenAI-compatible Advanced: the extra fields don't parse.")
        case .notAnObject:
            String(localized: "Enter a JSON object, in braces.", comment: "OpenAI-compatible Advanced: the extra fields are JSON but not an object.")
        case .fixedField(let name):
            String(localized: "“\(name)” is set by NovelHere and can't be an extra field.", comment: "OpenAI-compatible Advanced: an extra field would replace model, input, voice, speed or response_format.")
        }
    }
}
