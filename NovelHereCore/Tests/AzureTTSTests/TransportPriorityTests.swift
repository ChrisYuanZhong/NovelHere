import CoreModel
import Foundation
import ListeningContracts
import Testing
@testable import AzureTTS

/// Decision 85 (UPDATE 2): the scheduler's transport hint becomes the task's priority, set
/// before the task starts and moved while it runs (`setPriority`); nothing is canceled or
/// suspended for it. What HTTP/2 does with it is to be measured on a device.
@Suite struct TransportPriorityTests {
    @Test func theHintIsTheTasksPriority() {
        #expect(AzureSpeechClient.taskPriority(.awaited) == URLSessionTask.highPriority)
        #expect(AzureSpeechClient.taskPriority(.ahead) == URLSessionTask.defaultPriority)
        #expect(AzureSpeechClient.taskPriority(.background) == URLSessionTask.lowPriority)
    }

    /// A transfer's task takes a new priority while it runs; nothing else is asked of it.
    @Test func aRunningTransferTakesANewPriority() throws {
        let harness = try Harness(port: 9)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let url = try #require(URL(string: "http://127.0.0.1:9/cognitiveservices/v1"))
        let task = session.dataTask(with: url)
        task.priority = URLSessionTask.lowPriority
        let transfer = SynthesisTransfer(
            request: harness.request(), receiver: SynthesisEventQueue(), startedAt: 0, clock: SystemTimeSource(), onEnd: {})
        transfer.attach(task)

        transfer.setTaskPriority(AzureSpeechClient.taskPriority(.awaited))

        #expect(task.priority == URLSessionTask.highPriority)
        #expect(task.state == .suspended)
    }
}
