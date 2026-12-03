import CoreModel
import Foundation
import ListeningContracts
import Storage
import Testing
@testable import Listening

/// design-2 §2.4 through the facade: one trace per command, its stages in order with
/// milliseconds from the command on the listening clock; a start closes at the first
/// audio, a retune at its cut, any trace after 30 s; every payload is numbers and enums.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2))) struct StartupTraceTests {
    /// The startup entries of the log, oldest first.
    static func traces(_ rig: ServicesRig) async throws -> [StartupDiagnostic] {
        rig.database.diagnostics.flush()
        let entries = try await rig.database.diagnostics.page(limit: 10_000, kind: .startup)
        return entries.reversed().compactMap { entry in
            if case .startup(let stage) = entry.event { stage } else { nil }
        }
    }

    /// The fields of a value that are strings, by path (the diagnostics' "no String" rule).
    static func stringFields(in value: Any, path: String = "") -> [String] {
        let mirror = Mirror(reflecting: value)
        if value is String || value is Substring { return [path] }
        if mirror.displayStyle == .optional {
            return mirror.children.first.map { stringFields(in: $0.value, path: path) } ?? []
        }
        return mirror.children.enumerated().flatMap { index, child in
            stringFields(in: child.value, path: path + "." + (child.label ?? "\(index)"))
        }
    }

    /// The stages of the first trace of `kind`.
    static func firstTrace(of kind: StartupDiagnostic.Kind, in all: [StartupDiagnostic]) -> [StartupDiagnostic] {
        guard let id = all.first(where: { $0.kind == kind })?.trace else { return [] }
        return all.filter { $0.trace == id }
    }

    /// `stages` appear in this order, each at no fewer milliseconds than the one before.
    static func expectInOrder(_ trace: [StartupDiagnostic], _ stages: [StartupDiagnostic.Stage]) {
        var lastMilliseconds = 0
        var lastIndex = -1
        for stage in stages {
            guard let index = trace.firstIndex(where: { $0.stage == stage }) else {
                Issue.record("no \(stage) in \(trace.map(\.stage))")
                continue
            }
            #expect(index > lastIndex, "\(stage) after the stage before it: \(trace.map(\.stage))")
            #expect(trace[index].milliseconds >= lastMilliseconds, "\(stage) at \(trace[index].milliseconds) ms")
            lastIndex = index
            lastMilliseconds = trace[index].milliseconds
        }
    }

    @Test func aPlayIsTracedFromTheCommandToTheFirstAudio() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 5)

        let all = try await Self.traces(rig)
        let start = Self.firstTrace(of: .start, in: all)
        Self.expectInOrder(start, [
            .commandReceived, .demandSent, .demandReceived, .debounceSkipped, .requestSent, .firstAudioByte,
            .storedAnnounced, .itemQueued, .audioStarted,
        ])
        #expect(start.first?.stage == .commandReceived)
        #expect(start.first?.milliseconds == 0)
        #expect(start.last?.stage == .audioStarted, "a start closes at its first audio")
        #expect(start.filter(\.closesTrace).count == 1)
        #expect(start.first { $0.stage == .requestSent }?.characters.map { $0 > 0 } == true)
        #expect(!start.contains { $0.stage == .debounceEnded }, "Play does not wait for the seek debounce (F1)")
        for stage in all {
            #expect(Self.stringFields(in: DiagnosticEvent.startup(stage)) == [])
        }
    }

    @Test func aSpeedReleaseIsTracedToItsCut() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        let book = try await rig.importBook()
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 15)
        await rig.services.coordinator.setRate(1.5)
        await rig.run(for: 20)

        let retune = Self.firstTrace(of: .retune, in: try await Self.traces(rig))
        Self.expectInOrder(retune, [.commandReceived, .retuneAnchored, .demandReceived, .requestSent, .retuneCut])
        #expect(retune.last?.stage == .retuneCut, "a retune closes at its cut")
    }

    /// A Play whose audio never comes (the cloud holds its answers, and the on-device
    /// voice is never to take over): the trace gives up after 30 s.
    @Test func aTraceWithoutItsClosingStageGivesUpAfterThirtySeconds() async throws {
        let rig = ServicesRig()
        defer { rig.removeFiles() }
        try await rig.launch()
        try await rig.importConfig()
        // A Play's wait (decision 84) is the one that applies.
        try await rig.services.update(ListeningSettings.playStartGrace, to: .never)
        let book = try await rig.importBook()
        rig.cloud.holdAnswers(true)
        try await rig.services.coordinator.open(bookID: book.id, at: .bookStart)
        _ = try await rig.services.coordinator.play()
        await rig.run(for: 32, step: 1)
        let start = Self.firstTrace(of: .start, in: try await Self.traces(rig))
        #expect(start.first?.stage == .commandReceived)
        #expect(!start.contains { $0.stage == .audioStarted })
        let gaveUp = try #require(start.last)
        #expect(gaveUp.stage == .gaveUp)
        #expect((30_000...32_000).contains(gaveUp.milliseconds))
    }
}
