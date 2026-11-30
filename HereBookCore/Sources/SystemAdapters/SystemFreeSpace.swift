import Foundation
import ListeningCoordinator

/// `volumeAvailableCapacityForImportantUsage` of the Application Support volume (design-3
/// §3.5 "Free on iPhone", §6.7 the free-space wait). A required-reason API: HereBook's
/// `PrivacyInfo.xcprivacy` declares it (E174.1, 85F4.1). Read fresh on every call: the
/// volume changes under the app.
public struct SystemFreeSpace: FreeSpaceReading {
    private let directory: URL?

    /// - Parameter directory: a directory on the volume to measure; nil is the app's
    ///   Application Support directory.
    public init(directory: URL? = nil) {
        self.directory = directory
    }

    public func availableForImportantUsage() -> Int64? {
        guard let url = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let bytes = values.volumeAvailableCapacityForImportantUsage, bytes >= 0
        else { return nil }
        return bytes
    }
}
