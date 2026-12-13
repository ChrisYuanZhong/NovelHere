import Foundation

/// The privacy policy's text (App Store Review Guideline 5.1.1(i); PLAN M9), in headings and
/// short paragraphs, for 隐私政策 (`PrivacyPolicyView`) and the public page `docs/privacy.html`,
/// which a test keeps word for word the same in both languages. Each sentence was checked
/// against what the app does: the developer collects nothing; a server voice gets the book's
/// text only after the agreement; keys stay in this device's Keychain; stored audio is left
/// out of backups (`AudioStore`); the diagnostics log keeps 5,000 entries
/// (`DiagnosticsLog.defaultCapacity`) with no strings in its payloads; leftover keys are
/// deleted at the next launch (`removeOrphanedSecrets`).
enum PrivacyPolicyText {
    /// One heading and what follows it.
    struct Section: Identifiable, Hashable {
        enum Block: Hashable {
            case paragraph(String)
            case bullet(String)
        }

        /// Stable, for the list and the test.
        let id: String
        let heading: String
        let blocks: [Block]
    }

    /// The month the policy takes effect: the one value for the app and the public page.
    static let effectiveMonth = DateComponents(year: 2026, month: 12)

    /// "Effective: December 2026" / "生效日期：2026年12月".
    static func effectiveLine(locale: Locale = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        var components = effectiveMonth
        components.day = 15
        let date = calendar.date(from: components) ?? .distantPast
        let month = date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .gmt).year().month(.wide))
        return string("Effective: \(month)", locale, "Privacy policy: the month it takes effect (\"December 2026\").")
    }

    /// The section the developer's address follows (`SupportContact.email`).
    static let contactSectionID = "contact"

    /// The sections in order; the last is the contact section.
    static func sections(locale: Locale = .current) -> [Section] {
        [
            Section(
                id: "inShort", heading: string("In Short", locale, "Privacy policy: a heading."),
                blocks: [
                    .paragraph(string(
                        "NovelHere doesn't collect your data. Its developer has no server, no accounts, no analytics, no advertising and no tracking. Nothing about you or your books reaches the developer unless you choose to send it yourself.",
                        locale, "Privacy policy: In Short.")),
                ]),
            Section(
                id: "onYourDevice", heading: string("On Your Device", locale, "Privacy policy: a heading."),
                blocks: [
                    .paragraph(string(
                        "Your books, reading and listening positions, bookmarks, settings, themes and the pictures you choose for them, imported fonts, stored audio and the diagnostics log are kept by NovelHere on your device. They are included in the backups you make of your device (iCloud or a computer), except stored audio, which is left out.",
                        locale, "Privacy policy: On Your Device.")),
                    .paragraph(string(
                        "The diagnostics log records how NovelHere ran, such as how server-voice requests and playback went. It holds no book text and no keys, keeps only its latest 5,000 entries, and leaves your device only if you share it yourself with Export Log.",
                        locale, "Privacy policy: On Your Device.")),
                ]),
            Section(
                id: "serverVoices", heading: string("Server Voices (Optional)", locale, "Privacy policy: a heading."),
                blocks: [
                    .paragraph(string(
                        "NovelHere reads with the voices on your device unless you add a server voice and agree to send text to it. Only after you agree, and only when you listen with a server voice or download a book for offline listening, NovelHere sends the book's text to that voice's service to be turned into speech:",
                        locale, "Privacy policy: Server Voices (Optional).")),
                    .bullet(string(
                        "Microsoft Azure, with your own Azure key and the region you chose (the China regions are operated by 21Vianet); or",
                        locale, "Privacy policy: Server Voices (Optional).")),
                    .bullet(string(
                        "an OpenAI-compatible server at the address you entered (for example a server you run, or an online service you chose).",
                        locale, "Privacy policy: Server Voices (Optional).")),
                    .paragraph(string(
                        "With your agreement, NovelHere also gets that service's list of voices, checks your key with it, briefly contacts it to see whether it can be reached, and sends it a short sample sentence when you tap Play Sample. As with any internet connection, the service sees your device's IP address. If you enter an http:// address, the text (and your key, if any) is sent unencrypted; NovelHere warns you when you do.",
                        locale, "Privacy policy: Server Voices (Optional).")),
                    .paragraph(string(
                        "You sign up for or set up these services yourself. NovelHere's developer has no access to what you send them and no agreement with them about your data. Each service handles what it receives under its own terms and privacy policy and your account with it, so please read them before you agree.",
                        locale, "Privacy policy: Server Voices (Optional).")),
                    .paragraph(string(
                        "Your keys are kept in the iOS Keychain on this device only (not in iCloud Keychain) and are sent only to the service they belong to. Settings → Privacy lists the servers NovelHere sends to.",
                        locale, "Privacy policy: Server Voices (Optional).")),
                ]),
            Section(
                id: "localNetwork", heading: string("Local Network", locale, "Privacy policy: a heading."),
                blocks: [
                    .paragraph(string(
                        "If you add a server on your local network, iOS asks for permission to use it. NovelHere uses the local network only to reach that server.",
                        locale, "Privacy policy: Local Network.")),
                ]),
            Section(
                id: "apple", heading: string("Apple and Other Apps", locale, "Privacy policy: a heading."),
                blocks: [
                    .paragraph(string(
                        "Apple's on-device voices, Siri and Shortcuts, the downloadable Chinese fonts, notifications, the Photos picker and App Store downloads are provided by Apple under Apple's Privacy Policy. When you use Siri or Shortcuts with NovelHere, what you ask and what NovelHere answers (such as a book's title or the sentence being read) are handled by Apple. When you pick a picture for a theme, NovelHere receives only that picture, and it stays on your device. If you choose in iOS Settings to share analytics with app developers, Apple may pass crash reports on to the developer.",
                        locale, "Privacy policy: Apple and Other Apps.")),
                    .paragraph(string(
                        "Voices that another app adds to iOS, such as Piper, are provided by that app under its own privacy policy.",
                        locale, "Privacy policy: Apple and Other Apps.")),
                ]),
            Section(
                id: "choices", heading: string("Your Choices and Deleting Your Data", locale, "Privacy policy: a heading."),
                blocks: [
                    .bullet(string(
                        "Withdraw your agreement at any time in Settings → Privacy. After that, no text is sent, and books are read with on-device voices.",
                        locale, "Privacy policy: Your Choices and Deleting Your Data.")),
                    .bullet(string(
                        "Remove a server voice to delete its key from the Keychain.",
                        locale, "Privacy policy: Your Choices and Deleting Your Data.")),
                    .bullet(string(
                        "Delete a book to remove its file, positions, bookmarks and stored audio. Downloads can be deleted in Downloads.",
                        locale, "Privacy policy: Your Choices and Deleting Your Data.")),
                    .bullet(string(
                        "Deleting NovelHere removes everything it keeps on your device except keys in the Keychain, which iOS may keep. NovelHere deletes leftover keys the next time it is installed and opened. To delete them right away, remove your server voices before deleting the app.",
                        locale, "Privacy policy: Your Choices and Deleting Your Data.")),
                    .bullet(string(
                        "What a server-voice service keeps is up to that service and your account with it. Use that service's own controls to delete it.",
                        locale, "Privacy policy: Your Choices and Deleting Your Data.")),
                    .bullet(string(
                        "The developer holds no data about you apart from messages you send, so there is nothing else to ask the developer to show or delete.",
                        locale, "Privacy policy: Your Choices and Deleting Your Data.")),
                ]),
            Section(
                id: "children", heading: string("Children", locale, "Privacy policy: a heading."),
                blocks: [
                    .paragraph(string(
                        "NovelHere collects no data from anyone, including children.",
                        locale, "Privacy policy: Children.")),
                ]),
            Section(
                id: "changes", heading: string("Changes", locale, "Privacy policy: a heading."),
                blocks: [
                    .paragraph(string(
                        "If this policy changes, the new version will be published with a new effective date.",
                        locale, "Privacy policy: Changes.")),
                ]),
            Section(
                id: "contact", heading: string("Contact", locale, "Privacy policy: a heading."),
                blocks: [
                    .paragraph(string(
                        "Questions about this policy or NovelHere are welcome by email. A message you send is used only to answer you.",
                        locale, "Privacy policy: Contact.")),
                ]),
        ]
    }

    private static func string(_ resource: LocalizedStringResource, _ locale: Locale, _ comment: StaticString) -> String {
        var resource = resource
        resource.locale = locale
        return String(localized: resource)
    }
}
