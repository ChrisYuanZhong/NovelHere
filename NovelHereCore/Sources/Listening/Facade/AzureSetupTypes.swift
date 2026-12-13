import AudioCodec
import AzureTTS
import CoreModel
import Foundation
import ListeningContracts
import ListeningCoordinator
import ListeningScheduler
import Storage
import TTSConfig
import TTSControl

// The public types of the Azure setup and the voice editor (design-2 §7, §8), which
// `NovelHereServices+AzureSetup` takes and returns.

/// The region of the setup's page 1 (design-2 §7.2): a row of the table, or "Other
/// Region…" with a typed id (global cloud only).
public enum AzureRegionChoice: Sendable, Hashable {
    case listed(AzureRegion)
    case other(id: String)

    /// The region id: "eastasia", or the typed id trimmed.
    public var id: String {
        switch self {
        case .listed(let region): region.id
        case .other(let id): id.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// The speech host; nil for a typed id that is not lowercase letters and digits.
    public var host: String? {
        switch self {
        case .listed(let region): region.host
        case .other(let id): AzureRegion.otherRegionHost(id)
        }
    }

    var isOther: Bool {
        if case .other = self { true } else { false }
    }
}

/// Which key a one-off call uses: one typed in the setup and not saved yet, or a saved
/// config's (read from the Keychain by reference at send time, never into a view model).
/// Prints redacted.
public enum CloudCallKey: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    case unsaved(String)
    case config(id: String)

    var isUnsaved: Bool {
        if case .unsaved = self { true } else { false }
    }

    public var description: String {
        switch self {
        case .unsaved: "CloudCallKey.unsaved(<redacted>)"
        case .config(let id): "CloudCallKey.config(\(id))"
        }
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["key": description], displayStyle: .enum)
    }

    /// A key a request header can carry: visible ASCII only (an Azure key is 32 or 84
    /// letters and digits). Anything else is "This key has characters a key can't have."
    static func canBeAHeader(_ key: String) -> Bool {
        !key.isEmpty && key.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
    }
}

/// A region's voices as fetched (design-2 §7.4 "Cache"): the picker's list, kept in
/// `Application Support/VoiceLists/<host>.json` (public data, no key).
public struct AzureVoiceCatalog: Sendable, Equatable, Codable {
    public var host: String
    public var fetchedAt: Date
    public var voices: [AzureVoiceInfo]

    public init(host: String, fetchedAt: Date, voices: [AzureVoiceInfo]) {
        self.host = host
        self.fetchedAt = fetchedAt
        self.voices = voices
    }

    /// The voice the setup starts with (`AzureVoiceInfo.defaultVoice`).
    public func defaultVoice(appLocale: String) -> AzureVoiceInfo? {
        AzureVoiceInfo.defaultVoice(in: voices, appLocale: appLocale)
    }

    public func voice(named shortName: String) -> AzureVoiceInfo? {
        voices.first { $0.shortName == shortName }
    }

    static func read(from file: URL) -> AzureVoiceCatalog? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(AzureVoiceCatalog.self, from: data)
    }

    /// Replaces the cached file; a write that fails leaves the previous one.
    func write(to file: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(self) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}

/// Play Sample's request (design-2 §7.5): the draft voice settings, the sample text and the
/// key. The facade sends it at the request's `speed` (the draft's own; 1× for a Fixed Speed
/// voice).
public struct SampleRequest: Sendable, Equatable {
    /// The voice of either provider (decision 96).
    public var config: CloudVoiceConfig
    public var text: String
    /// The key: typed in the setup or a saved config's. For an OpenAI-compatible voice
    /// that uses no key, `.unsaved("")` or the config's.
    public var key: CloudCallKey
    /// The speed the sample is spoken at (requests-6 decision 49): the voice editor's draft
    /// speed; 1× in the setup, where a new voice starts at 1×.
    public var speed: Double

    public init(config: CloudVoiceConfig, text: String, key: CloudCallKey, speed: Double = PlaybackRate.normal) {
        self.config = config
        self.text = text
        self.key = key
        self.speed = PlaybackRate.normalized(speed)
    }

    /// A sample of an Azure voice.
    public init(config: AzureVoiceConfig, text: String, key: CloudCallKey, speed: Double = PlaybackRate.normal) {
        self.init(config: .azure(config), text: text, key: key, speed: speed)
    }

    /// A sample of an OpenAI-compatible server's voice.
    public init(
        config: OpenAICompatibleVoiceConfig, text: String, key: CloudCallKey, speed: Double = PlaybackRate.normal
    ) {
        self.init(config: .openAICompatible(config), text: text, key: key, speed: speed)
    }

    /// The sample text for a voice whose language isn't known (an OpenAI-compatible
    /// server's): the app's language, Chinese or English.
    public static func text(forLanguage language: String) -> String {
        sampleTexts[language.lowercased().hasPrefix("zh") ? "zh" : "en"] ?? sampleTexts["en"] ?? ""
    }

    /// Use the selected speaking language, or the voice's native locale on Automatic.
    /// Leave the sample unavailable if Azure adds a language we don't have text for.
    public static func text(for voice: AzureVoiceInfo, speakingLanguage: String? = nil) -> String? {
        let locale = (speakingLanguage ?? voice.locale).replacingOccurrences(of: "_", with: "-").lowercased()
        if let exact = sampleTexts[locale] { return exact }
        guard let language = locale.split(separator: "-").first else { return nil }
        return sampleTexts[String(language)]
    }

    static let sampleTexts: [String: String] = [
        "af": "Hallo, ek sal jou boeke met hierdie stem voorlees.",
        "am": "ሰላም፣ መጽሐፍትን በዚህ ድምፅ አነባለሁ።",
        "ar": "مرحبًا، سأقرأ لك كتبك بهذا الصوت.",
        "as": "নমস্কাৰ, মই এই মাতেৰে আপোনাক কিতাপ পঢ়ি শুনাম।",
        "az": "Salam, kitablarınızı bu səslə oxuyacağam.",
        "bg": "Здравейте, ще ви чета книги с този глас.",
        "bn": "নমস্কার, আমি এই কণ্ঠে আপনাকে বই পড়ে শোনাব।",
        "bs": "Zdravo, čitat ću vam knjige ovim glasom.",
        "ca": "Hola, et llegiré els llibres amb aquesta veu.",
        "cs": "Dobrý den, tímto hlasem vám budu číst knihy.",
        "cy": "Helo, byddaf yn darllen eich llyfrau yn y llais hwn.",
        "da": "Hej, jeg læser dine bøger højt med denne stemme.",
        "el": "Γεια σας, θα σας διαβάζω βιβλία με αυτή τη φωνή.",
        "et": "Tere, loen teile raamatuid selle häälega.",
        "eu": "Kaixo, ahots honekin irakurriko dizkizut liburuak.",
        "fa": "سلام، با این صدا برایتان کتاب می‌خوانم.",
        "fi": "Hei, luen kirjasi tällä äänellä.",
        "fil": "Kumusta, babasahin ko ang mga aklat mo sa boses na ito.",
        "ga": "Dia duit, léifidh mé do chuid leabhar leis an nguth seo.",
        "gl": "Ola, lereiche os libros con esta voz.",
        "gu": "નમસ્તે, હું તમને આ અવાજમાં પુસ્તકો વાંચી સંભળાવીશ.",
        "he": "שלום, אקרא לך ספרים בקול הזה.",
        "hi": "नमस्ते, इस आवाज़ में आप अपनी किताबें सुन सकते हैं।",
        "hr": "Pozdrav, čitat ću vam knjige ovim glasom.",
        "hu": "Üdvözlöm, ezen a hangon fogom felolvasni a könyveit.",
        "hy": "Բարև ձեզ, այս ձայնով կկարդամ ձեր գրքերը։",
        "id": "Halo, saya akan membacakan buku Anda dengan suara ini.",
        "is": "Halló, ég mun lesa bækurnar þínar með þessari rödd.",
        "it": "Ciao, leggerò i tuoi libri con questa voce.",
        "iu": "ᐊᐃ, ᖃᓄᐃᑉᐱᑦ ᐅᓪᓗᒥ?",
        "iu-latn-ca": "Ai, qanuippit ullumi?",
        "jv": "Sugeng enjing, kula badhé maosaken buku kanthi swara menika.",
        "ka": "გამარჯობა, ამ ხმით წაგიკითხავთ წიგნებს.",
        "kk": "Сәлеметсіз бе, кітаптарыңызды осы дауыспен оқып беремін.",
        "km": "សួស្តី ខ្ញុំនឹងអានសៀវភៅឱ្យអ្នកស្តាប់ដោយប្រើសំឡេងនេះ។",
        "kn": "ನಮಸ್ಕಾರ, ನಾನು ಈ ಧ್ವನಿಯಲ್ಲಿ ನಿಮಗೆ ಪುಸ್ತಕಗಳನ್ನು ಓದಿ ಕೇಳಿಸುತ್ತೇನೆ.",
        "lo": "ສະບາຍດີ ຂ້ອຍຈະອ່ານປຶ້ມໃຫ້ເຈົ້າຟັງດ້ວຍສຽງນີ້.",
        "lt": "Sveiki, šiuo balsu skaitysiu jums knygas.",
        "lv": "Labdien, šajā balsī es jums lasīšu grāmatas.",
        "mk": "Здраво, со овој глас ќе ви читам книги.",
        "ml": "നമസ്കാരം, ഈ ശബ്ദത്തിൽ ഞാൻ നിങ്ങൾക്ക് പുസ്തകങ്ങൾ വായിച്ചുതരാം.",
        "mn": "Сайн байна уу, би танд энэ хоолойгоор ном уншиж өгнө.",
        "mr": "नमस्कार, या आवाजात तुम्ही तुमची पुस्तके ऐकू शकता.",
        "ms": "Hai, saya akan membacakan buku anda dengan suara ini.",
        "mt": "Bonġu, se naqralek il-kotba b’dan il-leħen.",
        "my": "မင်္ဂလာပါ၊ ဒီအသံနဲ့ စာအုပ်တွေ ဖတ်ပြပါမယ်။",
        "nan": "你好，我會用這个聲共你讀冊。",
        "nb": "Hei, jeg skal lese bøkene dine med denne stemmen.",
        "ne": "नमस्ते, म तपाईंलाई यो आवाजमा किताब पढेर सुनाउनेछु।",
        "nl": "Hallo, ik lees je boeken voor met deze stem.",
        "or": "ନମସ୍କାର, ମୁଁ ଏହି ସ୍ୱରରେ ଆପଣଙ୍କୁ ବହି ପଢ଼ି ଶୁଣାଇବି।",
        "pa": "ਸਤ ਸ੍ਰੀ ਅਕਾਲ, ਤੁਸੀਂ ਇਸ ਆਵਾਜ਼ ਵਿੱਚ ਆਪਣੀਆਂ ਕਿਤਾਬਾਂ ਸੁਣ ਸਕਦੇ ਹੋ।",
        "pl": "Dzień dobry, tym głosem będę czytać twoje książki.",
        "ps": "سلام، زه به په دې غږ تاسو ته کتابونه ولولم.",
        "pt": "Olá, vou ler os seus livros com esta voz.",
        "ro": "Bună, îți voi citi cărțile cu această voce.",
        "ru": "Здравствуйте, этим голосом я буду читать вам книги.",
        "si": "ආයුබෝවන්, මම මේ හඬින් ඔබට පොත් කියවන්නම්.",
        "sk": "Dobrý deň, týmto hlasom vám budem čítať knihy.",
        "sl": "Pozdravljeni, s tem glasom vam bom bral knjige.",
        "so": "Salaan, waxaan codkan kuugu akhrin doonaa buugaagtaada.",
        "sq": "Përshëndetje, do t’ju lexoj librat me këtë zë.",
        "sr": "Здраво, читаћу вам књиге овим гласом.",
        "sr-latn-rs": "Zdravo, čitaću vam knjige ovim glasom.",
        "su": "Wilujeng enjing, abdi badé macakeun buku ku sora ieu.",
        "sv": "Hej, jag läser dina böcker med den här rösten.",
        "sw": "Habari, nitakusomea vitabu vyako kwa sauti hii.",
        "ta": "வணக்கம், இந்தக் குரலில் உங்களுக்குப் புத்தகங்களைப் படித்துக் காட்டுவேன்.",
        "te": "నమస్కారం, ఈ స్వరంతో మీకు పుస్తకాలు చదివి వినిపిస్తాను.",
        "th": "สวัสดี ฉันจะอ่านหนังสือให้คุณฟังด้วยเสียงนี้",
        "tr": "Merhaba, kitaplarınızı bu sesle okuyacağım.",
        "uk": "Вітаю, цим голосом я читатиму вам книжки.",
        "ur": "السلام علیکم، آپ اپنی کتابیں اس آواز میں سن سکتے ہیں۔",
        "uz": "Salom, kitoblaringizni shu ovozda o‘qib beraman.",
        "vi": "Xin chào, tôi sẽ đọc sách cho bạn bằng giọng này.",
        "wuu": "侬好，我会用搿个声音读书拨侬听。",
        "yue": "你好，我會用呢把聲讀書畀你聽。",
        "zh-hk": "你好，我會用呢把聲讀書畀你聽。",
        "zh-tw": "你好，我會用這個聲音為你朗讀。",
        "zu": "Sawubona, ngizokufundela izincwadi zakho ngaleli zwi.",
        "zh": "你好，我会用这个声音为你朗读。",
        "en": "Hello, I'll read your books in this voice.",
        "ja": "こんにちは。この声で本を読み上げます。",
        "ko": "안녕하세요. 이 목소리로 책을 읽어 드릴게요.",
        "fr": "Bonjour, je lirai vos livres avec cette voix.",
        "de": "Hallo, ich lese deine Bücher mit dieser Stimme vor.",
        "es": "Hola, leeré tus libros con esta voz.",
    ]
}

/// A decoded sample: canonical PCM (`CanonicalAudio`, 24 kHz mono), ready for the app's
/// `SamplePlayer`.
public struct SampleAudio: Sendable, Equatable {
    public var samples: [Float]
    /// What the request billed (`BillableCounter`).
    public var countedCharacters: Int

    public init(samples: [Float], countedCharacters: Int) {
        self.samples = samples
        self.countedCharacters = countedCharacters
    }

    public var duration: TimeInterval { CanonicalAudio.seconds(forSamples: samples.count) }
}

/// Page 3's Add (design-2 §7.7). Prints redacted.
public struct AzureVoiceSetup: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var name: String
    /// The key as typed (trimmed on use); it reaches only the Keychain.
    public var key: String
    /// The voice and options of page 2, with the region's host. Its `maxRequestCharacters`
    /// is replaced by `laterRequestSize`, and a speed in it is dropped.
    public var config: AzureVoiceConfig
    public var firstRequestSize: Int
    public var laterRequestSize: Int
    public var tier: ConfigTier

    public init(
        name: String, key: String, config: AzureVoiceConfig,
        firstRequestSize: Int = FirstRequestSize.defaultCharacters,
        laterRequestSize: Int = RequestSize.defaultCharacters, tier: ConfigTier = .unknown
    ) {
        self.name = name
        self.key = key
        self.config = config
        self.firstRequestSize = firstRequestSize
        self.laterRequestSize = laterRequestSize
        self.tier = tier
    }

    public var description: String { "AzureVoiceSetup(name: \(name), voice: \(config.voice), key: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["setup": description], displayStyle: .struct) }
}

/// One change of a saved voice's settings (design-2 §8.2). The sizes, tier and on switch
/// are columns: `AzureVoiceChanges` carries them with the edits.
public enum AzureVoiceEdit: Sendable, Equatable {
    /// Written to the `name` column and `_TTSName`.
    case name(String)
    /// Another voice of the region (`voiceChoices` gets its name and `display`). Options the
    /// new voice lacks are reset: style, style strength, role, speaking language, and the
    /// pitch for a Fixed Speed voice.
    case voice(AzureVoiceInfo, display: String)
    /// −50…+50 percent, 0 = the voice's own (no markup).
    case pitch(percent: Int)
    /// A style of the voice's `StyleList`; nil = No Style (the strength goes too).
    case style(String?)
    /// 0.1…2.0; nil = the default (1).
    case styleDegree(Double?)
    /// A role of the voice's `RolePlayList`; nil = No Role.
    case role(String?)
    /// A locale of the voice's speaking languages; nil = Automatic.
    case speakingLanguage(String?)
    /// An `X-Microsoft-OutputFormat` (Data Saver, Standard, High).
    case outputFormat(String)
}

extension AzureVoiceEdit {
    var isVoice: Bool {
        if case .voice = self { true } else { false }
    }
}

/// The voice editor's confirmed draft (decision 46), saved by `saveAzureVoice` in one write:
/// the edits in order (the voice first, so the options set after it are what stays), and
/// the columns that changed (nil keeps a column as stored).
public struct AzureVoiceChanges: Sendable, Equatable {
    public var edits: [AzureVoiceEdit]
    /// "Later Requests", clamped to `RequestSize.range`.
    public var requestSize: Int?
    /// "First Request", clamped to `FirstRequestSize.range`.
    public var firstRequestSize: Int?
    public var tier: ConfigTier?
    /// Use This Voice.
    public var isEnabled: Bool?
    /// The voice's own speed (requests-6 decision 49), `PlaybackRate.range`.
    public var speed: Double?
    /// The day the usage month starts (1...28, UTC; owner question 24), for every voice on
    /// the key.
    public var usageResetDay: Int?

    public init(
        edits: [AzureVoiceEdit] = [], requestSize: Int? = nil, firstRequestSize: Int? = nil, tier: ConfigTier? = nil,
        isEnabled: Bool? = nil, speed: Double? = nil, usageResetDay: Int? = nil
    ) {
        self.edits = edits
        self.requestSize = requestSize
        self.firstRequestSize = firstRequestSize
        self.tier = tier
        self.isEnabled = isEnabled
        self.speed = speed
        self.usageResetDay = usageResetDay
    }

    /// Nothing differs from the saved voice.
    public var isEmpty: Bool {
        edits.isEmpty && requestSize == nil && firstRequestSize == nil && tier == nil && isEnabled == nil && speed == nil
            && usageResetDay == nil
    }
}

/// What a saved change did.
public struct AzureVoiceEditResult: Sendable, Equatable {
    /// Options the new voice lacks were reset ("Some options were reset for this voice.").
    public var optionsReset: Bool
    /// The change made a new fingerprint: new audio for what is heard next.
    public var affectsAudio: Bool
    /// The voice whose stored audio (every speed of it) no config uses any more, for the
    /// earlier-audio row (design-2 §8.4: `audioSize(ofVoices:)`, `discardAudio(ofVoices:)`);
    /// nil when another config still uses it or the voice did not change.
    public var earlierVoice: VoiceFingerprint?

    public init(optionsReset: Bool = false, affectsAudio: Bool = false, earlierVoice: VoiceFingerprint? = nil) {
        self.optionsReset = optionsReset
        self.affectsAudio = affectsAudio
        self.earlierVoice = earlierVoice
    }
}
