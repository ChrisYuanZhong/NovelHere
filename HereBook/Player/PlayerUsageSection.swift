import Listening
import SwiftUI
import TTSControl

/// One subscription key's usage this month (PLAN 6.6, shown in 听书): counted characters
/// used of the allowance, about how many listening hours are left, and what was sent but
/// never came back as audio ("已发送未收到音频"). Information only; nothing is blocked by it.
struct PlayerUsageSection: View {
    @Environment(AppModel.self) private var model
    let meter: UsageMeter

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
                LabeledContent("Listening left") {
                    Text("About \(PlayerFormat.hours(hours)) hours")
                        .monospacedDigit()
                }
            }
            LabeledContent("Sent, no audio received") {
                Text(verbatim: PlayerFormat.count(totals.lost))
                    .monospacedDigit()
            }
        } header: {
            Text(verbatim: title)
        } footer: {
            if meter.countsCharactersAsSent {
                Text("Characters sent to the server. Counted since \(periodStart).")
            } else {
                Text("Characters as the service counts them: a Chinese character counts as two. Counted since \(periodStart).")
            }
        }
    }

    /// The configs that use the key, by name, in the user's order.
    private var title: String {
        let names = meter.configIDs.compactMap { id in model.configs.first { $0.id == id }?.name }
        return names.isEmpty ? String(localized: "Server voice") : names.formatted(.list(type: .and))
    }

    /// The period starts at midnight UTC on its reset day; shown as that calendar date.
    private var periodStart: String {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = .gmt
        return meter.period.start.formatted(style)
    }
}
