import ListeningContracts

extension PlaybackCoordinator {
    /// The renderer's speed: always 1x. The listening speed is a synthesis setting (cloud
    /// audio is made at it, the on-device voice speaks at it), so audio seconds are listening
    /// seconds and nothing divides by the speed (design-2 §1.7). `preferences.rate` is the
    /// user's speed: what the scheduler buys at, what the on-device voice renders at, and
    /// what is shown and saved. Now Playing shows book time at 1x with the real rate
    /// (`bookTiming`, `audibleSpeed`).
    static let renderRate = PlaybackRate.normal
}
