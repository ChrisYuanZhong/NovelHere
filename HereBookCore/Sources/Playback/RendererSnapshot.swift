import Foundation
import ListeningContracts

/// A look at the renderer's queue and settings (`EngineAudioRenderer.snapshot()`), for tests
/// in this package: what a test waits for before it renders, and what no event reports.
package struct RendererSnapshot: Sendable, Equatable {
    package struct Item: Sendable, Equatable {
        package var id: RenderItemID
        /// Samples accepted from the source so far.
        package var deliveredSamples: Int
        /// Samples of them the renderer still holds.
        package var heldSamples: Int
        package var sourceIsDone: Bool
        /// `started` was sent for it.
        package var hasStarted: Bool
        /// The pull task waits for the decode window to make room.
        package var isWaitingForRoom: Bool
    }

    package var isPlaying: Bool
    package var outputGain: Float
    package var subscriberCount: Int
    /// Samples on the player node that are not rendered yet.
    package var scheduledSamples: Int
    /// Times the player node was started since the graph was built. Every start after the
    /// first is a restart: inaudible offline, 30 to 45 ms of silence on audio hardware.
    package var playerStartCount: Int
    /// Buffers the player node held when it was last started.
    package var buffersAtLastStart: Int
    /// Graphs built since the renderer was made: a new one after a rebuild, an engine
    /// configuration change, a lost output or a failed play.
    package var graphsBuilt: Int
    package var items: [Item]
}
