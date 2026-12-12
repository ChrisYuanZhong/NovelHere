#if DEBUG
import CoreModel
import Foundation
import ListeningContracts
import Synchronization
import Testing
import TTSConfig
import TTSControl
@testable import AzureTTS

/// A store the test owns: the guard's "persistent UserDefaults" without UserDefaults.
final class MemorySpendGuardStore: SpendGuardStore {
    private let stored = Mutex<AzureSpendGuard.Budget?>(nil)
    private let writes = Mutex(0)

    init(_ remainder: AzureSpendGuard.Budget? = nil) {
        stored.withLock { $0 = remainder }
    }

    var remainder: AzureSpendGuard.Budget? { stored.withLock { $0 } }
    var writeCount: Int { writes.withLock { $0 } }

    func loadRemainder() -> AzureSpendGuard.Budget? { stored.withLock { $0 } }

    func saveRemainder(_ remainder: AzureSpendGuard.Budget) {
        stored.withLock { $0 = remainder }
        writes.withLock { $0 += 1 }
    }

    func removeRemainder() {
        stored.withLock { $0 = nil }
        writes.withLock { $0 += 1 }
    }
}

/// design-2 §2.5 and the build plan's §10: the guard must pass before any lane arms it.
/// It never re-arms, refuses before building, ignores the argument when a remainder is
/// stored, survives a new instance, and is absent from a Release build.
@Suite(.timeLimit(.minutes(1)))
struct AzureSpendGuardTests {
    typealias Budget = AzureSpendGuard.Budget

    static let secret = SecretReference(configID: Fake.configID)

    /// Builds a text request of `text` the way the scheduler's provider does.
    static func text(_ text: String = Fake.text, guard spendGuard: AzureSpendGuard) throws -> RequestFactory.Text {
        var fixture = GateFixture()
        let token = try fixture.textToken()
        let request = SynthesisRequest(token: token, text: text, config: Fake.config, secret: secret)
        return RequestFactory.text(request, secrets: Fake.secrets(), endpoint: nil, budget: spendGuard)
    }

    static func voiceList(guard spendGuard: AzureSpendGuard, secrets: any SecretStore = Fake.secrets()) -> RequestFactory.Text {
        RequestFactory.voiceList(
            host: Fake.config.host, secret: secret, secrets: secrets, timeoutSeconds: 15, endpoint: nil,
            budget: spendGuard)
    }

    static func sample(_ text: String, guard spendGuard: AzureSpendGuard) -> RequestFactory.Text {
        RequestFactory.sample(
            text: text, config: .azure(Fake.config), secret: secret, secrets: Fake.secrets(), timeoutSeconds: 15,
            endpoint: nil, budget: spendGuard)
    }

    static func isReady(_ text: RequestFactory.Text) -> Bool {
        if case .ready = text { true } else { false }
    }

    static func failure(_ text: RequestFactory.Text) -> LocalRequestFailure? {
        if case .failed(let failure) = text { failure } else { nil }
    }

    // MARK: Arming

    @Test func offWithNothingStored() throws {
        let store = MemorySpendGuardStore()
        let spendGuard = AzureSpendGuard(store: store)
        #expect(spendGuard.remainder == nil)
        #expect(!spendGuard.isArmed)
        for _ in 0..<30 { #expect(Self.isReady(try Self.text(guard: spendGuard))) }
        #expect(store.writeCount == 0)
        #expect(spendGuard.remainder == nil)
    }

    @Test func armsOnceAndNeverReArms() {
        let store = MemorySpendGuardStore()
        let events = Collected<AzureSpendGuard.Event>()
        let spendGuard = AzureSpendGuard(store: store) { events.append($0) }
        #expect(spendGuard.armIfUnarmed(requests: 24, characters: 5_500) == Budget(requests: 24, characters: 5_500))
        #expect(spendGuard.admitKeyedRequest(billedCharacters: 500))
        // The argument again, larger: ignored.
        #expect(spendGuard.armIfUnarmed(requests: 100, characters: 99_999) == Budget(requests: 23, characters: 5_000))
        #expect(store.remainder == Budget(requests: 23, characters: 5_000))
        #expect(events.values == [
            .armed(Budget(requests: 24, characters: 5_500)),
            .admitted(characters: 500, remaining: Budget(requests: 23, characters: 5_000)),
            .argumentIgnored(remaining: Budget(requests: 23, characters: 5_000)),
        ])
    }

    /// A relaunch with the argument passed again keeps the old remainder.
    @Test func ignoresTheArgumentWhenARemainderIsStoredAndSurvivesANewInstance() {
        let store = MemorySpendGuardStore()
        let first = AzureSpendGuard(store: store)
        first.armIfUnarmed(Budget(argument: "24:5500")!)
        #expect(first.admitKeyedRequest(billedCharacters: 1_450))
        #expect(first.admitKeyedRequest(billedCharacters: 0))

        let relaunched = AzureSpendGuard(store: store)
        #expect(relaunched.remainder == Budget(requests: 22, characters: 4_050))
        relaunched.armIfUnarmed(Budget(argument: "24:5500")!)
        #expect(relaunched.remainder == Budget(requests: 22, characters: 4_050))
        #expect(AzureSpendGuard(store: store).remainder == Budget(requests: 22, characters: 4_050))
    }

    @Test func onlyAResetRearms() {
        let store = MemorySpendGuardStore(Budget(requests: 1, characters: 10))
        let spendGuard = AzureSpendGuard(store: store)
        spendGuard.reset()
        #expect(spendGuard.remainder == nil)
        #expect(store.remainder == nil)
        #expect(AzureSpendGuard(store: store).remainder == nil)
        #expect(spendGuard.armIfUnarmed(requests: 3, characters: 300) == Budget(requests: 3, characters: 300))
        #expect(AzureSpendGuard(store: store).remainder == Budget(requests: 3, characters: 300))
    }

    @Test(arguments: [
        ("24:5500", Budget(requests: 24, characters: 5_500) as Budget?), (" 1:0 ", Budget(requests: 1, characters: 0)),
        ("24", nil), ("a:b", nil), ("-1:5", nil), ("1:-5", nil), ("", nil), ("1:2:3", nil), ("1.5:200", nil),
    ])
    func theArgumentsForm(argument: String, budget: Budget?) {
        #expect(Budget(argument: argument) == budget)
        if let budget { #expect(Budget(argument: budget.description) == budget) }
    }

    // MARK: Refusing

    /// A request beyond the remainder is never built, whichever limit it passes.
    @Test func refusesBeforeBuilding() throws {
        let counted = BillableCounter.count(text: Fake.text, config: Fake.config)
        let byCharacters = AzureSpendGuard(store: MemorySpendGuardStore(Budget(requests: 5, characters: counted - 1)))
        #expect(Self.failure(try Self.text(guard: byCharacters)) == .spendGuard)
        #expect(byCharacters.remainder == Budget(requests: 5, characters: counted - 1))
        #expect(byCharacters.refusals == 1)

        let byRequests = AzureSpendGuard(store: MemorySpendGuardStore(Budget(requests: 1, characters: 10_000)))
        #expect(Self.isReady(try Self.text(guard: byRequests)))
        #expect(byRequests.remainder == Budget(requests: 0, characters: 10_000 - counted))
        #expect(Self.failure(try Self.text(guard: byRequests)) == .spendGuard)
        // Exhausted: every keyed request is refused, the voice list included.
        #expect(Self.failure(Self.voiceList(guard: byRequests)) == .spendGuard)
        #expect(Self.failure(Self.sample("你好。", guard: byRequests)) == .spendGuard)
    }

    /// Synthesis, the sample and the voice list are all keyed requests: each is counted,
    /// with `BillableCounter`'s count (0 for the voice list).
    @Test func countsEveryKeyedRequestWithItsBilledCharacters() throws {
        let spendGuard = AzureSpendGuard(store: MemorySpendGuardStore(Budget(requests: 10, characters: 2_000)))
        #expect(Self.isReady(try Self.text(guard: spendGuard)))
        let synthesis = BillableCounter.count(text: Fake.text, config: Fake.config)
        #expect(spendGuard.remainder == Budget(requests: 9, characters: 2_000 - synthesis))

        let sampleText = "你好，我会用这个声音为你朗读。"
        #expect(Self.isReady(Self.sample(sampleText, guard: spendGuard)))
        let sample = BillableCounter.count(text: sampleText, config: Fake.config)
        #expect(spendGuard.remainder == Budget(requests: 8, characters: 2_000 - synthesis - sample))

        #expect(Self.isReady(Self.voiceList(guard: spendGuard)))
        #expect(spendGuard.remainder == Budget(requests: 7, characters: 2_000 - synthesis - sample))
    }

    /// The markup is billed: at 1.5× the request is counted 31 characters higher.
    @Test func theCountIncludesTheMarkup() throws {
        let spendGuard = AzureSpendGuard(store: MemorySpendGuardStore(Budget(requests: 10, characters: 2_000)))
        var fast = Fake.config
        fast.serverRate = "1.50"
        let plain = BillableCounter.count(text: "你好。", config: Fake.config)
        _ = RequestFactory.sample(
            text: "你好。", config: .azure(fast), secret: Self.secret, secrets: Fake.secrets(), timeoutSeconds: 15, endpoint: nil,
            budget: spendGuard)
        #expect(spendGuard.remainder == Budget(requests: 9, characters: 2_000 - plain - 31))
    }

    /// Keyless checks carry no key and bill nothing: counted for the log, never refused.
    @Test func keylessChecksAreCountedAndNeverRefused() {
        let events = Collected<AzureSpendGuard.Event>()
        let exhausted = AzureSpendGuard(store: MemorySpendGuardStore(Budget(requests: 0, characters: 0))) {
            events.append($0)
        }
        for _ in 0..<3 {
            #expect(RequestFactory.check(host: Fake.host, timeoutSeconds: 8, endpoint: nil, budget: exhausted) != nil)
        }
        #expect(exhausted.keylessChecks == 3)
        #expect(exhausted.remainder == Budget(requests: 0, characters: 0))
        #expect(events.values == [.keylessCheck(count: 1), .keylessCheck(count: 2), .keylessCheck(count: 3)])
    }

    /// What fails without sending costs nothing: a missing key is found before the guard,
    /// and a key that cannot be a header gives its request back.
    @Test func aRequestThatIsNotBuiltCostsNothing() throws {
        let spendGuard = AzureSpendGuard(store: MemorySpendGuardStore(Budget(requests: 2, characters: 500)))
        #expect(Self.failure(Self.voiceList(guard: spendGuard, secrets: InMemorySecretStore())) == .configUnusable)
        #expect(Self.failure(Self.voiceList(guard: spendGuard, secrets: Fake.secrets(key: "abc\u{7}def"))) == .configUnusable)
        #expect(Self.failure(Self.sample("……", guard: spendGuard)) == .nothingToSay)
        #expect(spendGuard.remainder == Budget(requests: 2, characters: 500))
    }

    /// End to end through the provider: the refused request never reaches the server, and
    /// it settles as an unusable config would.
    @Test func theProviderNeverSendsARefusedRequest() async throws {
        let server = try await LoopbackServer.start { connection, _ in
            guard await connection.readRequest() != nil else { return }
            await connection.send(responseHead(200, ["Content-Type: audio/mpeg", "Content-Length: 4"]))
            await connection.send(Fake.audio(4))
        }
        let spendGuard = AzureSpendGuard(store: MemorySpendGuardStore(Budget(requests: 1, characters: 1_000)))
        var fixture = GateFixture()
        let client = AzureSpeechClient(
            secrets: Fake.secrets(), clock: SystemTimeSource(),
            endpoint: EndpointOverride(scheme: "http", host: "127.0.0.1", port: server.port), metricsObserver: nil,
            budget: spendGuard)

        let first = SynthesisEventQueue()
        client.synthesize(
            SynthesisRequest(token: try fixture.textToken(), text: Fake.text, config: Fake.config, secret: Self.secret),
            to: first)
        let sent = try await Transcript(draining: first).completion()
        #expect(sent.localFailure == nil)
        #expect(sent.report.httpStatus == 200)

        fixture.clock.advance(by: 2)
        let second = SynthesisEventQueue()
        client.synthesize(
            SynthesisRequest(token: try fixture.textToken(), text: Fake.text, config: Fake.config, secret: Self.secret),
            to: second)
        let refused = try await Transcript(draining: second).completion()
        #expect(refused.localFailure == .spendGuard)
        #expect(refused.outcome() == .neverSent(.policy))
        #expect(refused.report == AttemptReport(requestStarted: false, bodyFullySent: false))
        #expect(server.requests.count == 1)
        #expect(server.connectionCount == 1)
    }

    // MARK: The process's guard

    @Test func theInstalledGuardIsWhatProvidersAsk() {
        // Unarmed, so the other suites running now are not limited by it.
        let spendGuard = AzureSpendGuard(store: MemorySpendGuardStore())
        AzureSpendGuard.install(spendGuard)
        #expect(AzureSpendGuard.installed === spendGuard)
        #expect(RequestFactory.installedBudget() as? AzureSpendGuard === spendGuard)
        AzureSpendGuard.install(nil)
        #expect(AzureSpendGuard.installed == nil)
        #expect(RequestFactory.installedBudget() == nil)
    }

    @Test func userDefaultsKeepTwoNumbersUnderTheirOwnKey() throws {
        let suite = "NovelHereTests.spendGuard.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSpendGuardStore(defaults: defaults)
        #expect(UserDefaultsSpendGuardStore.remainderKey == "NHAzureBudgetRemainder")
        #expect(store.loadRemainder() == nil)
        AzureSpendGuard(store: store).armIfUnarmed(requests: 24, characters: 5_500)
        #expect(defaults.dictionary(forKey: "NHAzureBudgetRemainder")?.keys.sorted() == ["characters", "requests"])
        // A new store over the same defaults: a relaunch.
        let relaunched = AzureSpendGuard(store: UserDefaultsSpendGuardStore(defaults: defaults))
        #expect(relaunched.remainder == Budget(requests: 24, characters: 5_500))
        #expect(relaunched.admitKeyedRequest(billedCharacters: 40))
        #expect(UserDefaultsSpendGuardStore(defaults: defaults).loadRemainder() == Budget(requests: 23, characters: 5_460))
        relaunched.reset()
        #expect(defaults.object(forKey: "NHAzureBudgetRemainder") == nil)
        // A value of another shape reads as none.
        defaults.set("24:5500", forKey: "NHAzureBudgetRemainder")
        #expect(store.loadRemainder() == nil)
    }

    // MARK: Release builds

    /// The guard is compiled only under DEBUG: its file is one `#if DEBUG` block, and every
    /// other source of the package names it only inside such a block. (Integration also
    /// runs `strings` on the Release app for `AzureSpendGuard` and `NHAzureBudget`.)
    @Test func isAbsentFromAReleaseBuild() throws {
        let sources = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources")
        let guardFile = try String(contentsOf: sources.appending(path: "AzureTTS/AzureSpendGuard.swift"), encoding: .utf8)
        let lines = guardFile.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines.first == "#if DEBUG")
        #expect(lines.last(where: { !$0.isEmpty }) == "#endif")
        #expect(lines.count { $0.hasPrefix("#if") } == 1)

        let names = ["AzureSpendGuard", "SpendGuardStore", "NHAzureBudget"]
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var checked = 0
        for case let url as URL in files where url.pathExtension == "swift" && url.lastPathComponent != "AzureSpendGuard.swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            var conditions: [Bool] = []
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("#if") {
                    conditions.append(trimmed == "#if DEBUG")
                } else if trimmed.hasPrefix("#else") || trimmed.hasPrefix("#elseif") {
                    if !conditions.isEmpty { conditions[conditions.count - 1] = false }
                } else if trimmed.hasPrefix("#endif") {
                    _ = conditions.popLast()
                } else if !trimmed.hasPrefix("///"), !trimmed.hasPrefix("//"),
                          names.contains(where: { trimmed.contains($0) }) {
                    checked += 1
                    #expect(conditions.contains(true), "\(url.lastPathComponent):\(number + 1) names the guard outside #if DEBUG")
                }
            }
        }
        #expect(checked >= 1)
    }
}
#endif
