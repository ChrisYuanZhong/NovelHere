import Foundation
import ListeningContracts
import Testing
@testable import Storage

/// The startup trace's line in the system log (DEBUG, design-2 §2.4): numbers and enums
/// only, in the shape `/tmp/hb-next/scripts/startup-trace.py` reads.
@Suite struct StartupLogLineTests {
    #if DEBUG
    @Test func aStageIsOneLineOfNumbersAndEnums() {
        let stage = StartupDiagnostic(
            trace: 42, kind: .retune, stage: .retuneAnchored, milliseconds: 3, characters: 1_675,
            waitedFor: [.waitingForCheck, .textInFlight])
        #expect(DiagnosticsLog.startupLine(stage)
            == "startup trace=42 kind=retune stage=retuneAnchored ms=3 characters=1675 waited=waitingForCheck,textInFlight")
        let bare = StartupDiagnostic(trace: 7, kind: .start, stage: .audioStarted, milliseconds: 741)
        #expect(DiagnosticsLog.startupLine(bare) == "startup trace=7 kind=start stage=audioStarted ms=741 characters=- waited=-")
    }
    #endif
}
