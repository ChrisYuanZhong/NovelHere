import Listening
import SwiftUI
import TTSControl

/// A saved voice's usage settings on its Advanced page (owner question 24, PLAN 6.6): the
/// day its usage month starts (UTC), and Calibrate Usage (校准用量), which sets this month's
/// count to the figure the provider shows, since the key may also be used outside NovelHere.
/// Both are the key's: every voice on it shares them. The day is part of the editor's
/// draft (decision 46), saved by its checkmark; a calibration is a figure, not a setting,
/// and is set at once. Shown only while the voice's key has a meter.
struct UsageSettingsSection: View {
    let configID: String
    @Binding var resetDay: Int

    @Environment(AppModel.self) private var model
    @State private var isCalibrating = false
    @State private var calibrationText = ""

    var body: some View {
        if let meter = model.usage.first(where: { $0.configIDs.contains(configID) }) {
            Section {
                Picker(selection: $resetDay) {
                    ForEach(Array(UsagePeriod.resetDayRange), id: \.self) { day in
                        Text(Self.dayText(day)).tag(day)
                    }
                } label: {
                    Text("Usage Resets On", comment: "A server voice's Advanced page: the day of the month (UTC) its usage month starts (PLAN 6.6).")
                }
                Button {
                    calibrationText = ""
                    isCalibrating = true
                } label: {
                    Text("Calibrate Usage…", comment: "A server voice's Advanced page: set this month's usage to the figure the provider shows (校准用量, PLAN 6.6); it asks for the figure.")
                }
                .alert(
                    Text("Calibrate Usage", comment: "Title of the alert that sets this month's usage to the figure the provider shows (校准用量, PLAN 6.6)."),
                    isPresented: $isCalibrating
                ) {
                    TextField(text: $calibrationText) {
                        Text("Characters This Month", comment: "Calibrate Usage: the field for the characters used this month, as the provider shows them.")
                    }
                    .keyboardType(.numberPad)
                    Button("Cancel", role: .cancel) {}
                    Button {
                        calibrate()
                    } label: {
                        Text("Set", comment: "Calibrate Usage: sets this month's usage to the figure typed.")
                    }
                    .disabled(Self.figure(calibrationText) == nil)
                } message: {
                    Text("Enter the characters used this month, as your provider shows them. NovelHere has counted \(PlayerFormat.count(Self.used(meter))).", comment: "Calibrate Usage: what to type; the characters NovelHere counted this month.")
                }
            } header: {
                Text("Usage", comment: "A server voice's page: the section with this month's characters.")
            } footer: {
                Text("Usage is counted from this day of each month (UTC). If the key is also used outside NovelHere, Calibrate Usage sets this month's count to the figure your provider shows.", comment: "A server voice's Advanced page: the footer of the usage month's first day and Calibrate Usage (PLAN 6.6).")
            }
        }
    }

    /// "Day 15".
    static func dayText(_ day: Int) -> String {
        String(localized: "Day \(day)", comment: "A server voice's Advanced page: a day of the month the usage month may start on.")
    }

    /// What the meter shows as used: received, lost and still in flight.
    static func used(_ meter: UsageMeter) -> Int {
        meter.totals.committed + meter.totals.lost + meter.totals.pending
    }

    /// The typed figure, digits only (a pasted "123,456" too); nothing when there are none.
    static func figure(_ text: String) -> Int? {
        let digits = text.filter(\.isASCII).filter(\.isNumber)
        guard !digits.isEmpty, digits.count <= 12 else { return nil }
        return Int(digits)
    }

    private func calibrate() {
        guard let used = Self.figure(calibrationText) else { return }
        let services = model.services
        let configID = configID
        Task { await services.calibrateUsage(configID: configID, used: used) }
    }
}
