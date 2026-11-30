import Foundation
import Testing
@testable import HereBook

/// The free team's 7-day signing (design-3 §5.8, C11): the profile's end read from the
/// bytes of `embedded.mobileprovision`, and the warning in the last 3 days.
struct ProvisioningExpiryTests {
    private static let expiry: Date = {
        var components = DateComponents()
        components.timeZone = TimeZone(identifier: "UTC")
        (components.year, components.month, components.day, components.hour) = (2026, 12, 6, 9)
        return Calendar(identifier: .gregorian).date(from: components)!
    }()

    /// A property list wrapped in signature bytes, as `embedded.mobileprovision` is (a CMS
    /// container with the plist inside in plain text).
    private func profile(devices: [String]? = ["00008110-000A1B2C3D4E5F60"], expiry: Date? = expiry) throws -> Data {
        var plist: [String: Any] = ["Name": "iOS Team Provisioning Profile: *", "TeamName": "Personal Team"]
        if let devices { plist["ProvisionedDevices"] = devices }
        if let expiry { plist["ExpirationDate"] = expiry }
        let xml = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        var data = Data([0x30, 0x82, 0x2A, 0x5B, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02, 0xA0])
        data.append(xml)
        data.append(Data([0xA0, 0x82, 0x0E, 0x00, 0x30, 0x82, 0x04, 0x00, 0x3C, 0x2F]))
        return data
    }

    @Test func aDevelopmentProfileGivesItsEnd() throws {
        #expect(ProvisioningExpiry.expirationDate(profileData: try profile()) == Self.expiry)
    }

    @Test func noDevicesIsNotADevelopmentProfile() throws {
        #expect(ProvisioningExpiry.expirationDate(profileData: try profile(devices: nil)) == nil)
        #expect(ProvisioningExpiry.expirationDate(profileData: try profile(devices: [])) == nil)
    }

    @Test func unreadableBytesGiveNothing() throws {
        #expect(ProvisioningExpiry.expirationDate(profileData: Data()) == nil)
        #expect(ProvisioningExpiry.expirationDate(profileData: Data([0x30, 0x82, 0x00, 0x01])) == nil)
        #expect(ProvisioningExpiry.expirationDate(profileData: Data("<?xml version=\"1.0\"?><plist><dict>".utf8)) == nil)
        let broken = Data("<?xml version=\"1.0\"?><plist><dict><key>ExpirationDate</key></plist>".utf8)
        #expect(ProvisioningExpiry.expirationDate(profileData: broken) == nil)
        #expect(ProvisioningExpiry.expirationDate(profileData: try profile(expiry: nil)) == nil)
    }

    @Test func theWarningStartsThreeDaysBefore() {
        let now = Self.expiry
        #expect(!ProvisioningExpiry.isWarning(expiry: now.addingTimeInterval(4 * 86_400), now: now))
        #expect(!ProvisioningExpiry.isWarning(expiry: now.addingTimeInterval(3 * 86_400 + 60), now: now))
        #expect(ProvisioningExpiry.isWarning(expiry: now.addingTimeInterval(3 * 86_400), now: now))
        #expect(ProvisioningExpiry.isWarning(expiry: now.addingTimeInterval(2 * 86_400), now: now))
        #expect(ProvisioningExpiry.isWarning(expiry: now.addingTimeInterval(-60), now: now))
    }
}
