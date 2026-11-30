import Foundation
import SwiftUI

/// When this build stops opening (design-3 §5.8, plan C11). The owner's builds are signed
/// by a free personal team with 7-day profiles; when the profile ends, iOS won't open
/// HereBook until it is refreshed or reinstalled, though the downloads stay on disk.
///
/// Read from the app's `embedded.mobileprovision`: a signed container with the profile's
/// property list inside in plain text. The bytes from `<?xml` to `</plist>` are decoded and
/// `ExpirationDate` read, only when the profile lists `ProvisionedDevices` (a development
/// or ad hoc profile). App Store and simulator builds carry no such file: nothing shows.
enum ProvisioningExpiry {
    /// The warning starts this long before the end.
    nonisolated static let warningInterval: TimeInterval = 3 * 86_400

    /// This build's profile end, read once; nil when it has none. `-HBFakeProvisioningExpiry`
    /// (DEBUG) stands in for it.
    static let current: Date? = {
        #if DEBUG
            if let fake = DownloadsDebug.fakeProvisioningExpiry { return fake }
        #endif
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe)
        else { return nil }
        return expirationDate(profileData: data)
    }()

    /// The profile's `ExpirationDate`; nil for a profile with no `ProvisionedDevices`, no
    /// property list inside, or one that can't be read.
    nonisolated static func expirationDate(profileData data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return nil }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let devices = plist["ProvisionedDevices"] as? [Any], !devices.isEmpty,
              let date = plist["ExpirationDate"] as? Date
        else { return nil }
        return date
    }

    /// In the last 3 days the line becomes a warning.
    nonisolated static func isWarning(expiry: Date, now: Date = .now) -> Bool {
        expiry.timeIntervalSince(now) <= warningInterval
    }
}

/// The signing line (design-3 §5.8, C11) for the Downloads list's header and Settings →
/// Storage: "This build can be opened until Dec 6.", and in the last 3 days a warning
/// with an icon. Shows nothing when the build has no development profile.
struct ProvisioningExpiryLine: View {
    var expiry: Date? = ProvisioningExpiry.current

    var body: some View {
        if let expiry {
            if ProvisioningExpiry.isWarning(expiry: expiry) {
                Label {
                    Text(DownloadText.signingLine(expiry: expiry, isWarning: true))
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            } else {
                Text(DownloadText.signingLine(expiry: expiry, isWarning: false))
            }
        }
    }
}
