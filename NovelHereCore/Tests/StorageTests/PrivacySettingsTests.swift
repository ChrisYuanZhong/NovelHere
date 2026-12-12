import Foundation
import Testing
@testable import Storage

/// `PrivacySettings.cloudConsent`: nil until given, the date exactly as given, nil again when
/// withdrawn, and kept in the file across a reopen (PLAN 14: consent before the first cloud
/// request, asked once).
@Suite struct PrivacySettingsTests {
    @Test func theConsentIsNilUntilGivenAndAfterWithdrawal() async throws {
        let (database, _) = try makeDatabase()
        #expect(try await database.settings.value(for: PrivacySettings.cloudConsent) == nil)
        let agreed = Date(timeIntervalSinceReferenceDate: 815_000_000.123_456_7)
        try await database.settings.set(agreed, for: PrivacySettings.cloudConsent)
        #expect(try await database.settings.value(for: PrivacySettings.cloudConsent) == agreed)
        try await database.settings.set(nil, for: PrivacySettings.cloudConsent)
        #expect(try await database.settings.value(for: PrivacySettings.cloudConsent) == nil)
    }

    @Test func theConsentSurvivesReopeningTheFile() async throws {
        let directory = try TemporaryDirectory()
        let agreed = Date(timeIntervalSinceReferenceDate: 815_000_000.5)
        try await directory.open().settings.set(agreed, for: PrivacySettings.cloudConsent)
        #expect(try await directory.open().settings.value(for: PrivacySettings.cloudConsent) == agreed)
    }

    /// The row's name is part of the stored format: a rename would forget every consent.
    @Test func theKeyNameIsFixed() {
        #expect(PrivacySettings.cloudConsent.name == "privacy.cloudConsent")
    }
}
