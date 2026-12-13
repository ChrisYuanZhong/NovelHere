import Foundation

/// What's an OpenAI-Compatible Server? (decision 124): the guide pushed by the row under the
/// key on the OpenAI-compatible setup's first page, in English and Chinese. It says what such
/// a server is (a speech program or an online service that takes the same requests as
/// OpenAI's speech API; the Chinese UI calls that interface 标准语音接口), that none is needed
/// to listen, and names servers that work; then what to enter, a server on your own network,
/// voices and speed, costs and limits, privacy, and the fix for five failure messages, each
/// quoted as the app words it (`OpenAICompatibleText.message`).
///
/// Pure data, like `PrivacyPolicyText`: every sentence is a string of the catalog, whose
/// comment starts "Server guide:", resolved for an explicit locale, so a test reads both
/// languages in one run. URLs and the link titles that are only a name are data. Two blocks
/// are English only, verbatim and never catalog keys: OpenAI's own service (its shutdown
/// date and the regions it doesn't serve) and OpenRouter. Without them the Chinese guide
/// names OpenAI once, in its first sentence, the only Chinese text of the app that does.
///
/// Written 2026-12-12 from the app's code and the servers' own pages, then checked by a fact
/// and a language review. No "free" (decision 101).
enum OpenAICompatibleGuide {
    /// A section as shown: its header (none for the intro) and its blocks.
    struct Section: Identifiable, Hashable {
        /// Stable, for the list and the tests ("intro", "choose").
        let id: String
        let header: String?
        let blocks: [Block]
    }

    /// A paragraph, a link row or a troubleshooting line.
    struct Block: Identifiable, Hashable {
        enum Content: Hashable {
            case paragraph(String)
            /// A row that opens `url` in Safari: the title, and a note under it.
            case link(title: String, note: String, url: URL)
            /// The start of one of the app's failure messages, in quotes, and what to do.
            case trouble(message: String, fix: String)
        }

        /// Stable, for the list and the tests ("intro.what").
        let id: String
        let content: Content
    }

    /// The row under the key on the setup's first page.
    static let rowTitle = LocalizedStringResource("What's an OpenAI-Compatible Server?", comment: "Server guide: the row on the OpenAI-compatible setup's first page, under the API key, that opens the guide. In Chinese the type is 自定义语音服务器 (decision 124).")
    /// The guide's navigation title (the row is too long for an inline title).
    static let title = LocalizedStringResource("Server Guide", comment: "Server guide: the guide's navigation title (inline), like Replacement Guide.")
    /// The footer of the empty last section.
    static let footer = LocalizedStringResource("Written in December 2026. Servers and services change, so some names may differ a little.", comment: "Server guide: the footer of the empty last section, like How to Get a Key's.")

    /// The language the app shows, as the bundle runs in it: the guide is read in it.
    static var appLocale: Locale { Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en") }

    /// The guide in `locale`'s language; in Chinese, without the English-only blocks.
    static func sections(locale: Locale) -> [Section] {
        let isChinese = locale.language.languageCode == .chinese
        return written.map { section in
            Section(
                id: section.id, header: section.header.map { string($0, locale) },
                blocks: section.blocks.compactMap { $0.block(locale: locale, isChinese: isChinese) })
        }
    }

    /// A string of the guide in `locale`'s language.
    static func string(_ resource: LocalizedStringResource, _ locale: Locale) -> String {
        var resource = resource
        resource.locale = locale
        return String(localized: resource)
    }

    /// Every string of the guide that is in the catalog, the row, the title and the footer
    /// included.
    static var catalogResources: [LocalizedStringResource] {
        [rowTitle, title]
            + written.flatMap { section in (section.header.map { [$0] } ?? []) + section.blocks.flatMap(\.resources) }
            + [footer]
    }

    // MARK: - The text

    private enum LinkTitle {
        /// A name that reads the same in every language: data, not a string of the catalog.
        case brand(String)
        case localized(LocalizedStringResource)

        func text(_ locale: Locale) -> String {
            switch self {
            case .brand(let name): name
            case .localized(let resource): OpenAICompatibleGuide.string(resource, locale)
            }
        }

        var resources: [LocalizedStringResource] {
            switch self {
            case .brand: []
            case .localized(let resource): [resource]
            }
        }
    }

    private enum WrittenBlock {
        case paragraph(String, LocalizedStringResource)
        case link(String, title: LinkTitle, note: LocalizedStringResource, url: URL)
        case trouble(String, message: LocalizedStringResource, fix: LocalizedStringResource)
        /// English only, verbatim, never a key of the catalog (decision 124): left out in
        /// Chinese.
        case englishOnly(String, Block.Content)

        func block(locale: Locale, isChinese: Bool) -> Block? {
            switch self {
            case .paragraph(let id, let text):
                Block(id: id, content: .paragraph(OpenAICompatibleGuide.string(text, locale)))
            case .link(let id, let title, let note, let url):
                Block(id: id, content: .link(
                    title: title.text(locale), note: OpenAICompatibleGuide.string(note, locale), url: url))
            case .trouble(let id, let message, let fix):
                Block(id: id, content: .trouble(
                    message: OpenAICompatibleGuide.string(message, locale), fix: OpenAICompatibleGuide.string(fix, locale)))
            case .englishOnly(let id, let content):
                isChinese ? nil : Block(id: id, content: content)
            }
        }

        var resources: [LocalizedStringResource] {
            switch self {
            case .paragraph(_, let text): [text]
            case .link(_, let title, let note, _): title.resources + [note]
            case .trouble(_, let message, let fix): [message, fix]
            case .englishOnly: []
            }
        }
    }

    private struct Written {
        let id: String
        let header: LocalizedStringResource?
        let blocks: [WrittenBlock]
    }

    private static let written: [Written] = [
        Written(
            id: "intro", header: nil,
            blocks: [
                .paragraph("intro.what", LocalizedStringResource("An OpenAI-compatible server is a speech program you run on your own computer, or an online speech service, that takes the same requests as OpenAI's speech API. NovelHere sends it the book's text, and it sends the speech back as MP3 audio.", comment: "Server guide: the intro, what the server type is. The only Chinese text in the app that names OpenAI (decision 124); the Chinese also names the interface 标准语音接口, the term the Add Voice line and the not-compatible failure use.")),
                .englishOnly("intro.openai", .paragraph("OpenAI's own service (https://api.openai.com/v1) takes these requests only until January 6, 2027, the shutdown date OpenAI set for its speech API's models, and it doesn't serve China mainland, Hong Kong or Macau.")),
                .paragraph("intro.need", LocalizedStringResource("You don't need one to listen: without a server voice, NovelHere reads with the voices on this device.", comment: "Server guide: the intro, whether the reader needs one.")),
            ]),
        Written(
            id: "choose", header: LocalizedStringResource("1. Choose a Server", comment: "Server guide: step 1's header."),
            blocks: [
                .paragraph("choose.local", LocalizedStringResource("Programs you run on your own computer, usually with no key:", comment: "Server guide: step 1, the lead-in of the self-hosted programs' links.")),
                .link(
                    "link.kokoro", title: .brand("Kokoro-FastAPI"),
                    note: LocalizedStringResource("Best for English: the Kokoro model's voice list grades its best English voice A and its Chinese voices D.", comment: "Server guide: step 1, the note under the Kokoro-FastAPI link."),
                    url: URL(string: "https://github.com/remsky/Kokoro-FastAPI")!),
                .link(
                    "link.localai", title: .brand("LocalAI"),
                    note: LocalizedStringResource("For Chinese, use its Qwen3-TTS voices, with {\"language\": \"zh\"} in Extra Fields in Advanced. For MP3, ffmpeg must be installed too.", comment: "Server guide: step 1, the note under the LocalAI link. Keep the JSON as it is, with straight quotes."),
                    url: URL(string: "https://github.com/mudler/LocalAI")!),
                .link(
                    "link.chatterbox", title: .brand("Chatterbox-TTS-Server"),
                    note: LocalizedStringResource("For Chinese, choose its Multilingual engine (23 languages) on the server's web page, and save Chinese there as the default language.", comment: "Server guide: step 1, the note under the Chatterbox-TTS-Server link."),
                    url: URL(string: "https://github.com/devnen/Chatterbox-TTS-Server")!),
                .paragraph("choose.online", LocalizedStringResource("Online services, with a key from your account there:", comment: "Server guide: step 1, the lead-in of the online services' links.")),
                .link(
                    "link.siliconflow", title: .localized(LocalizedStringResource("SiliconFlow 硅基流动", comment: "Server guide: step 1, the SiliconFlow link's title (in Chinese only its Chinese name) and its note. Keep the address and the voice name as they are.")),
                    note: LocalizedStringResource("A service in China mainland, at https://api.siliconflow.cn/v1. Voice names begin with the model name, as in FunAudioLLM/CosyVoice2-0.5B:alex.", comment: "Server guide: step 1, the SiliconFlow link's title (in Chinese only its Chinese name) and its note. Keep the address and the voice name as they are."),
                    url: URL(string: "https://docs.siliconflow.cn/docs/userguide/capabilities/text-to-speech")!),
                .englishOnly(
                    "link.openrouter",
                    .link(
                        title: "OpenRouter", note: "Speech models from several makers, at https://openrouter.ai/api/v1.",
                        url: URL(string: "https://openrouter.ai/docs/guides/overview/multimodal/tts")!)),
            ]),
        Written(
            id: "add", header: LocalizedStringResource("2. Add the Server", comment: "Server guide: step 2's header."),
            blocks: [
                .paragraph("add.address", LocalizedStringResource("Address: the address its documentation gives (the base URL), usually ending in /v1. If you type just a name such as api.example.com, NovelHere makes it https://api.example.com/v1.", comment: "Server guide: step 2, the Address field. Keep the addresses as they are.")),
                .paragraph("add.key", LocalizedStringResource("API Key: the key from the service; leave it empty if the server needs none.", comment: "Server guide: step 2, the API Key field.")),
                .paragraph("add.lists", LocalizedStringResource("After you tap Next, choose the model and voice from the server's lists, or type the names its documentation gives. A service's model list may include models that can't speak, or, like OpenRouter's, none that can; then type the model's name.", comment: "Server guide: step 2, the model and the voice on the next page. The Chinese doesn't name OpenRouter (decision 124).")),
            ]),
        Written(
            id: "network", header: LocalizedStringResource("A Server on Your Own Network", comment: "Server guide: the header of the section about a server on the local network."),
            blocks: [
                .paragraph("network.address", LocalizedStringResource("A server's instructions often give an address with localhost, but here that would mean this device, not your computer. Use the computer's local IP address and the server's port instead, such as http://192.168.1.10:8880/v1, with this device and the computer on the same network (the same Wi-Fi, for example). The computer must stay on, with the server running, while you listen or download.", comment: "Server guide: local network, the address to use. Keep localhost and the address as they are.")),
                .paragraph("network.http", LocalizedStringResource("If the server doesn't use https, type http:// at the start of the address. NovelHere then warns that the book's text, and the key if any, are sent unencrypted; use such a server only on a network you trust.", comment: "Server guide: local network, an http address and its warning.")),
                .paragraph("network.permission", LocalizedStringResource("iOS asks whether NovelHere may use your local network; allow it. If checking the server then says “No internet connection”, tap Next again once you've allowed it; if you didn't, turn on Local Network for NovelHere in the Settings app.", comment: "Server guide: local network, iOS's Local Network permission. The quoted message is the app's “No internet connection.” without its period.")),
            ]),
        Written(
            id: "voices", header: LocalizedStringResource("Voices and Speed", comment: "Server guide: the header of the section about voices and speed."),
            blocks: [
                .paragraph("voices.list", LocalizedStringResource("The voice list comes from the server. If the server gives none, NovelHere lists OpenAI's voice names (alloy and others), which not every server takes; use Add Voice Name… to add the names yours takes.", comment: "Server guide: voices, the voice list. The Chinese calls OpenAI's voice names 标准语音名称 and doesn't name OpenAI (decision 124). Keep alloy as it is.")),
                .paragraph("voices.speed", LocalizedStringResource("These voices can read at 0.25× to 4×, and the server makes the change. If a speed fails or sounds no different, turn off Server Changes Speed in Advanced; the voice then always reads at 1×.", comment: "Server guide: voices, the speed range and Server Changes Speed.")),
            ]),
        Written(
            id: "costs", header: LocalizedStringResource("Costs and Limits", comment: "Server guide: the header of the section about costs and limits."),
            blocks: [
                .paragraph("costs.billing", LocalizedStringResource("An online service bills your account there at its own prices, and may count bytes or tokens rather than characters, so its figures can differ from NovelHere's. Monthly Allowance in Advanced stops nothing: it shows how many characters NovelHere has sent this month against the number you set.", comment: "Server guide: costs, who bills and what Monthly Allowance does.")),
                .paragraph("costs.requests", LocalizedStringResource("Later Requests in Advanced sets the characters per request (up to 4,096); keep it within the service's own limit. A server on your own computer usually makes one answer at a time, so keep Requests at Once at 1.", comment: "Server guide: costs, Later Requests and Requests at Once.")),
                .paragraph("costs.slow", LocalizedStringResource("If a server makes speech more slowly than it's read aloud, playback waits for it, or an on-device voice reads in its place; use Download for Offline ahead of time instead.", comment: "Server guide: costs, a server slower than the reading.")),
            ]),
        Written(
            id: "privacy", header: LocalizedStringResource("Your Privacy", comment: "Server guide: the header of the privacy section."),
            blocks: [
                .paragraph("privacy.text", LocalizedStringResource("Nothing is sent until you agree on the Server Voices and Your Privacy page. After that, the book's text goes only to the server you added, and the key, kept in the Keychain on this device, goes only to that server too.", comment: "Server guide: privacy, consent and where the text and the key go.")),
            ]),
        Written(
            id: "trouble", header: LocalizedStringResource("If It Doesn't Work", comment: "Server guide: the header of the troubleshooting section."),
            blocks: [
                .trouble(
                    "trouble.reach",
                    message: LocalizedStringResource("“Couldn't reach the server.”", comment: "Server guide: troubleshooting, a failure message (the lead, the start of the app's own message in quotes) and its fix."),
                    fix: LocalizedStringResource("Is the server running, are the address and port right, and is this device on the same network as the computer? Does the computer's firewall let the port through? A server that takes over a minute to make a sample shows this too.", comment: "Server guide: troubleshooting, a failure message (the lead, the start of the app's own message in quotes) and its fix.")),
                .trouble(
                    "trouble.notCompatible",
                    message: LocalizedStringResource("“This address answered, but not as an OpenAI-compatible server.”", comment: "Server guide: troubleshooting, a failure message (the lead, the start of the app's own message in quotes) and its fix."),
                    fix: LocalizedStringResource("The address leads to something else, such as a web page.", comment: "Server guide: troubleshooting, a failure message (the lead, the start of the app's own message in quotes) and its fix.")),
                .trouble(
                    "trouble.secure",
                    message: LocalizedStringResource("“Couldn't connect to the server securely…”", comment: "Server guide: troubleshooting, a failure message (the lead, the start of the app's own message in quotes) and its fix."),
                    fix: LocalizedStringResource("If this network needs you to sign in, sign in first. Otherwise, use the exact address the server gives: NovelHere doesn't follow redirects, and accepts only certificates this device trusts.", comment: "Server guide: troubleshooting, a failure message (the lead, the start of the app's own message in quotes) and its fix.")),
                .trouble(
                    "trouble.refused",
                    message: LocalizedStringResource("“The server refused the request…”", comment: "Server guide: troubleshooting, a failure message (the lead, the start of the app's own message in quotes) and its fix."),
                    fix: LocalizedStringResource("The server's reason follows, if it gave one. Often the model or voice name is wrong; with 404, the address may be.", comment: "Server guide: troubleshooting, a failure message (the lead, the start of the app's own message in quotes) and its fix.")),
                .trouble(
                    "trouble.badAudio",
                    message: LocalizedStringResource("“The server's answer isn't MP3 audio NovelHere can play.”", comment: "Server guide: troubleshooting, a failure message (the lead, the start of the app's own message in quotes) and its fix."),
                    fix: LocalizedStringResource("The server must send MP3 audio; if it has a setting for the audio format, choose MP3.", comment: "Server guide: troubleshooting, a failure message (the lead, the start of the app's own message in quotes) and its fix.")),
            ]),
    ]
}
