import ListeningContracts

extension PlaybackCoordinator {
    /// The renderer's speed: always 1x. The listening speed is a synthesis setting (cloud
    /// audio is made at it), so audio seconds are listening seconds and nothing divides by
    /// the speed. `preferences.rate` stays the user's speed for display and saving.
    static let renderRate = PlaybackRate.normal
}
