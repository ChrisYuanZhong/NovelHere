import Foundation
import Listening
import Observation
import Storage
import SwiftUI

/// Bindings for values that are saved through the facade and come back through the model's
/// mirror of a stream (settings, a config's switches).
///
/// A control shows the value it was set to until the mirror shows it too: read straight
/// from the mirror, a toggle would flick back for the moment between the tap and the
/// stream's delivery. A failed save drops the pending value and is kept in `failure` for
/// an alert.
@Observable
final class PendingChanges {
    /// What a control was set to, by the name of what it changes, while it is saved.
    private var values: [String: any Sendable] = [:]
    /// The last save that failed, worded for an alert.
    var failure: String?

    private struct Pending<Value: Sendable>: Sendable {
        let value: Value
    }

    /// - Parameters:
    ///   - name: what the control changes; one name per value.
    ///   - stored: the value as the model's mirror holds it.
    ///   - write: saves a value; returns the failure's wording, nil when it was saved.
    func binding<Value: Sendable & Equatable>(
        _ name: String, stored: @escaping () -> Value, write: @escaping (Value) async -> String?
    ) -> Binding<Value> {
        Binding(
            get: { (self.values[name] as? Pending<Value>)?.value ?? stored() },
            set: { value in
                self.values[name] = Pending(value: value)
                Task {
                    if let failure = await write(value) {
                        self.failure = failure
                    } else {
                        await Self.untilMirrored { stored() == value }
                    }
                    // A later change of the same control owns the pending value now.
                    if (self.values[name] as? Pending<Value>)?.value == value { self.values[name] = nil }
                }
            })
    }

    /// A listening setting (`ListeningSettings`), saved with `NovelHereServices.update`.
    func setting<Value>(
        _ key: SettingKey<Value>, in model: AppModel, _ read: @escaping (ListeningSettingsValues) -> Value
    ) -> Binding<Value> {
        binding("setting." + key.name, stored: { read(model.settings) }) { value in
            do throws(StorageError) {
                try await model.services.update(key, to: value)
                return nil
            } catch {
                return error.message
            }
        }
    }

    /// Returns once `condition` holds, or after `timeout`: the model mirrors the facade's
    /// streams a moment after a write returns. `condition` reads the model's observable
    /// mirror, so it is checked again at each change of what it read (`Observations`); the
    /// timeout is only a safety net, so a stream that never delivers can't hang a screen.
    static func untilMirrored(timeout: Duration = .seconds(2), _ condition: @escaping @MainActor () -> Bool) async {
        guard !condition() else { return }
        if #available(iOS 26, *) {
            let holds = Observations { condition() }
            await untilFirst(timeout: timeout) {
                for await mirrored in holds where mirrored { return }
            }
        } else {
            await untilFirst(timeout: timeout) { await untilTracked(condition) }
        }
    }

    /// Returns when `wait` returns or after `timeout`, whichever is first; canceling ends the
    /// other (an iteration of `Observations` returns nil when its task is canceled).
    private static func untilFirst(timeout: Duration, _ wait: @escaping @Sendable () async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await wait() }
            group.addTask {
                try? await Task.sleep(for: timeout)
            }
            await group.next()
            group.cancelAll()
        }
    }

    /// `untilMirrored`'s wait before iOS 26 (no `Observations`): `condition` is read under
    /// observation tracking and read again after each change of what it read, until it
    /// holds or the task is canceled.
    @MainActor
    private static func untilTracked(_ condition: @escaping @MainActor () -> Bool) async {
        let change = ChangeSignal()
        while !Task.isCancelled {
            var holds = false
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    change.continuation = continuation
                    holds = withObservationTracking(condition) {
                        Task { @MainActor in change.fire() }
                    }
                    if holds || Task.isCancelled { change.fire() }
                }
            } onCancel: {
                Task { @MainActor in change.fire() }
            }
            if holds { return }
        }
    }
}

/// Resumes the one wait of `untilTracked` once, whoever comes first: a change, the
/// condition holding, or a cancellation.
@MainActor
private final class ChangeSignal {
    var continuation: CheckedContinuation<Void, Never>?

    func fire() {
        continuation?.resume()
        continuation = nil
    }
}

extension View {
    /// The alert for a change that could not be saved.
    func saveFailureAlert(_ message: Binding<String?>) -> some View {
        alert(
            "Couldn't Save the Change",
            isPresented: Binding(get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } }),
            presenting: message.wrappedValue
        ) { _ in
            Button("OK") {}
        } message: { text in
            Text(text)
        }
    }
}
