import Listening
import SwiftUI
import TTSControl

/// One subscription key's usage this month (PLAN 6.6): counted characters used of the
/// allowance, about how many listening hours are left, and what was sent but never came back
/// as audio ("已发送未收到音频"). Information only; nothing is blocked by it. 听书 shows the
/// voice in use's only; each server voice's page shows its own (decision 97).
struct PlayerUsageSection: View {
    @Environment(AppModel.self) private var model
    let meter: UsageMeter
    /// On a voice's page: the voice. The header says Usage, and the footer names the other
    /// voices that share the count. Nil in 听书, where the header names every voice on it.
    var configID: String?

    var body: some View {
        let totals = meter.totals
        // What Azure counts: received, lost and still in flight (the facade's hours-left
        // figure subtracts the same three).
        let used = totals.committed + totals.lost + totals.pending
        Section {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Used") {
                    if let allowance = meter.monthlyAllowance {
                        Text("\(PlayerFormat.count(used)) of \(PlayerFormat.count(allowance))")
                            .monospacedDigit()
                    } else {
                        Text(verbatim: PlayerFormat.count(used))
                            .monospacedDigit()
                    }
                }
                if let allowance = meter.monthlyAllowance, allowance > 0 {
                    ProgressView(value: Double(min(used, allowance)), total: Double(allowance))
                        .accessibilityHidden(true)
                }
            }
            if let hours = meter.hoursLeft {
                LabeledContent("Listening Left") {
                    Text("About \(PlayerFormat.hours(hours)) hours")
                        .monospacedDigit()
                }
            }
            LabeledContent("Sent, No Audio Received") {
                Text(verbatim: PlayerFormat.count(totals.lost))
                    .monospacedDigit()
            }
        } header: {
            if configID != nil {
                Text("Usage", comment: "A server voice's page: the section with this month's characters.")
            } else {
                Text(verbatim: title)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if meter.countsCharactersAsSent {
                    Text("Characters sent to the server. Counted since \(periodStart).")
                } else {
                    Text("Characters sent to Azure, including the voice settings each request carries. Counted since \(periodStart).", comment: "Footer of an Azure voice's usage meter; %@ is the first day of the accounting month.")
                }
                if let others = sharedWith {
                    Text("Counted together with \(others), which uses the same key and server.", comment: "A server voice's usage: other voices share the count; the names of those voices.")
                }
            }
        }
    }

    /// The configs that use the key, by name, in the user's order.
    private var title: String {
        let names = names(of: meter.configIDs)
        return names.isEmpty ? String(localized: "Server Voice") : names.formatted(.list(type: .and))
    }

    /// On a voice's page: the other voices counted with it, by name; nil when none.
    private var sharedWith: String? {
        guard let configID else { return nil }
        let names = names(of: meter.configIDs.filter { $0 != configID })
        return names.isEmpty ? nil : names.formatted(.list(type: .and))
    }

    private func names(of ids: [String]) -> [String] {
        ids.compactMap { id in model.configs.first { $0.id == id }?.name }
    }

    /// The period starts at midnight UTC on its reset day; shown as that calendar date.
    private var periodStart: String {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = .gmt
        return meter.period.start.formatted(style)
    }
}
