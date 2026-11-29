import CoreModel

/// The built-in display-text -> TTS-text rules (PLAN 6.10).
///
/// FROZEN: stored audio is validated by a hash of TTS text, so the output of `apply` for a
/// given input must never change. Everything here works on explicit code-point tables, not on
/// Foundation / ICU character classes, which follow the Unicode version of the running OS.
/// `TTSPipelineTests` pins exact outputs.
enum BuiltInTTSRules {
    static let version = 1

    /// Cleaned TTS text, or "" when the sentence must not be spoken.
    static func apply(_ text: String) -> String {
        var scalars: [Unicode.Scalar] = text.unicodeScalars.filter { $0.value != attachmentPlaceholder }
        scalars = removingFootnoteMarkers(scalars)
        scalars = collapsingWhitespace(scalars)
        if isSkipped(scalars) { return "" }
        return string(scalars)
    }

    /// Runs of whitespace become one U+0020; leading and trailing whitespace is dropped.
    static func collapseWhitespace(_ text: String) -> String {
        string(collapsingWhitespace(Array(text.unicodeScalars)))
    }

    static func hasSpeakableContent(_ text: String) -> Bool {
        text.unicodeScalars.contains { isSpeakable($0.value) }
    }

    // MARK: - Code-point classes

    private static let attachmentPlaceholder: UInt32 = 0xFFFC

    static func isWhitespace(_ value: UInt32) -> Bool {
        switch value {
        case 0x09...0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
            true
        default:
            false
        }
    }

    /// The shared table in CoreModel: the provider's send check uses the same one.
    static func isSpeakable(_ value: UInt32) -> Bool {
        SpeakableText.isSpeakable(value)
    }

    private static func asciiLowercased(_ value: UInt32) -> UInt32 {
        (0x41...0x5A).contains(value) ? value + 0x20 : value
    }

    private static func isASCIIDigitOrLetter(_ value: UInt32) -> Bool {
        (0x30...0x39).contains(value) || (0x61...0x7A).contains(value) || (0x41...0x5A).contains(value)
    }

    private static func string(_ scalars: [Unicode.Scalar]) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    private static func collapsingWhitespace(_ scalars: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var result: [Unicode.Scalar] = []
        result.reserveCapacity(scalars.count)
        var pendingSpace = false
        for scalar in scalars {
            if isWhitespace(scalar.value) {
                pendingSpace = !result.isEmpty
            } else {
                if pendingSpace { result.append(" ") }
                pendingSpace = false
                result.append(scalar)
            }
        }
        return result
    }

    // MARK: - Footnote markers

    /// Removes note references: a circled number (① … ㊿) or a bracketed number
    /// ("[1]", "［１］", "〔1〕", "[注1]").
    ///
    /// A marker is a reference, and removed, when it is attached to the word before it
    /// ("鲁迅①曾说", "word[1]"), directly follows a removed marker ("[1][2]"), or is not followed
    /// by text ("这句话。①"). A marker that opens the text it labels ("①首先……", "[1] 注释") is kept.
    private static func removingFootnoteMarkers(_ scalars: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var result: [Unicode.Scalar] = []
        result.reserveCapacity(scalars.count)
        var removedJustBefore = false
        var index = 0
        while index < scalars.count {
            guard let length = markerLength(in: scalars, at: index) else {
                result.append(scalars[index])
                removedJustBefore = false
                index += 1
                continue
            }
            let end = index + length
            let attached = removedJustBefore || (index > 0 && isSpeakable(scalars[index - 1].value))
            var next = end
            while next < scalars.count, isWhitespace(scalars[next].value) { next += 1 }
            let labelsFollowingText = next < scalars.count
                && isSpeakable(scalars[next].value)
                && markerLength(in: scalars, at: next) == nil
            if attached || !labelsFollowingText {
                removedJustBefore = true
            } else {
                result.append(contentsOf: scalars[index..<end])
                removedJustBefore = false
            }
            index = end
        }
        return result
    }

    private static func isCircledNumber(_ value: UInt32) -> Bool {
        switch value {
        case 0x2460...0x2473, 0x3251...0x325F, 0x32B1...0x32BF: true   // ①–⑳, ㉑–㉟, ㊱–㊿
        default: false
        }
    }

    private static func markerLength(in scalars: [Unicode.Scalar], at index: Int) -> Int? {
        let first = scalars[index].value
        if isCircledNumber(first) { return 1 }

        let closer: UInt32
        switch first {
        case 0x5B: closer = 0x5D        // [ ]
        case 0xFF3B: closer = 0xFF3D    // ［ ］
        case 0x3014: closer = 0x3015    // 〔 〕
        default: return nil
        }
        var cursor = index + 1
        if cursor < scalars.count, scalars[cursor].value == 0x6CE8 { cursor += 1 }   // 注
        let digitsStart = cursor
        while cursor < scalars.count, cursor - digitsStart < 4 {
            let value = scalars[cursor].value
            guard (0x30...0x39).contains(value) || (0xFF10...0xFF19).contains(value) else { break }
            cursor += 1
        }
        guard (1...3).contains(cursor - digitsStart), cursor < scalars.count,
              scalars[cursor].value == closer else { return nil }
        return cursor + 1 - index
    }

    // MARK: - Sentences that are not spoken

    /// Longest junk line (in speakable characters) the vocabulary rules look at.
    private static let maxJunkLength = 40

    private static func isSkipped(_ scalars: [Unicode.Scalar]) -> Bool {
        let core = scalars.map(\.value).filter(isSpeakable).map(asciiLowercased)
        if core.isEmpty { return true }                       // punctuation, symbols, whitespace only
        if endMarkers.contains(core) { return true }
        if core.count <= maxJunkLength,
           canSegment(core, fillers: promoFillers, keys: promoRequests, requiresKey: true) {
            return true
        }
        return isSiteAd(scalars)
    }

    private static func words(_ list: [String]) -> [[UInt32]] {
        list.map { $0.unicodeScalars.map(\.value) }
    }

    /// End-of-chapter markers; matched against the whole sentence without punctuation.
    private static let endMarkers: Set<[UInt32]> = Set(words([
        "本章完", "本章终", "本章完结", "本章结束", "本章未完", "本章未完待续", "未完待续",
    ]))

    /// "求月票" style requests. A promo line consists only of these and of `promoFillers`,
    /// with at least one request.
    private static let promoRequests = words([
        "求月票", "求推荐票", "求推荐", "求收藏", "求订阅", "求首订", "求全订", "求追读",
        "求打赏", "求票票", "求票", "求支持", "求评论", "求关注",
    ])

    private static let promoFillers = words([
        "月票", "推荐票", "推荐", "收藏", "订阅", "首订", "全订", "追读", "打赏", "票票", "评论",
        "新书期", "新书", "跪", "拜谢", "拜托", "谢谢", "多谢", "感谢", "大家", "各位", "书友",
        "读者", "兄弟", "们", "啦", "了", "啊", "呀", "哦", "吧", "和", "及", "与", "还有", "各种",
        "继续", "顺便", "再", "也", "ps",
    ])

    /// Words that, next to a web address, make a line a site advertisement.
    private static let adWords = words([
        "最快", "最新", "更新", "更新快", "章节", "手机", "手机版", "阅读", "用户", "请", "请到",
        "访问", "浏览", "网址", "本站", "地址", "域名", "首发", "首发于", "本书", "本文", "一秒",
        "记住", "天才", "牢记", "收藏", "关注", "无弹窗", "无广告", "无错", "免费", "全文", "全集",
        "小说", "网", "中文", "文学", "看书", "就上", "到", "来", "来自", "为您提供", "提供",
        "精彩", "的", "在", "登陆", "登录", "下载", "支持", "正版", "百度", "搜索", "笔趣阁",
        "更多", "尽在", "转载", "请注明", "出处", "由", "整理", "发布", "电子书", "txt",
    ])

    /// True if `core` is a concatenation of vocabulary words (with at least one key word
    /// when `requiresKey`).
    private static func canSegment(
        _ core: [UInt32], fillers: [[UInt32]], keys: [[UInt32]], requiresKey: Bool
    ) -> Bool {
        let count = core.count
        var plain = [Bool](repeating: false, count: count + 1)
        var keyed = [Bool](repeating: false, count: count + 1)
        plain[0] = true
        func matches(_ word: [UInt32], at start: Int) -> Bool {
            start + word.count <= count && core[start..<start + word.count].elementsEqual(word)
        }
        for start in 0..<count where plain[start] || keyed[start] {
            for word in fillers where matches(word, at: start) {
                if plain[start] { plain[start + word.count] = true }
                if keyed[start] { keyed[start + word.count] = true }
            }
            for word in keys where matches(word, at: start) {
                keyed[start + word.count] = true
            }
        }
        return keyed[count] || (!requiresKey && plain[count])
    }

    // MARK: - Web addresses

    private enum AddressKind { case none, weak, strong }

    private static let topLevelDomains: Set<[UInt32]> = Set(words([
        "com", "net", "org", "cn", "cc", "me", "io", "info", "xyz", "top", "la", "tv", "co",
        "vip", "biz", "app", "site", "club", "wang", "fun",
    ]))

    /// A bare URL, or a URL / domain name surrounded only by ad vocabulary.
    /// A bare domain without "http(s)://" or "www." (such as "ASP.NET") is never skipped alone.
    private static func isSiteAd(_ scalars: [Unicode.Scalar]) -> Bool {
        func isAddressCharacter(_ value: UInt32) -> Bool { (0x21...0x7E).contains(value) }
        var remainder: [UInt32] = []
        var strongest = AddressKind.none
        var index = 0
        while index < scalars.count {
            let value = scalars[index].value
            guard isAddressCharacter(value) else {
                if isSpeakable(value) { remainder.append(value) }
                index += 1
                continue
            }
            var end = index
            while end < scalars.count, isAddressCharacter(scalars[end].value) { end += 1 }
            let run = scalars[index..<end].map { asciiLowercased($0.value) }
            switch addressKind(of: run) {
            case .strong: strongest = .strong
            case .weak: if strongest == .none { strongest = .weak }
            case .none: remainder.append(contentsOf: run.filter(isSpeakable))
            }
            index = end
        }
        switch strongest {
        case .none: return false
        case .weak where remainder.isEmpty: return false
        case .strong where remainder.isEmpty: return true
        default:
            return remainder.count <= maxJunkLength
                && canSegment(remainder, fillers: adWords, keys: [], requiresKey: false)
        }
    }

    /// `run` is a lower-cased run of printable ASCII.
    private static func addressKind(of run: [UInt32]) -> AddressKind {
        var token = run[...]
        while let first = token.first, !isASCIIDigitOrLetter(first) { token = token.dropFirst() }
        while let last = token.last, !isASCIIDigitOrLetter(last), last != 0x2F { token = token.dropLast() }

        for scheme in ["http://", "https://"] {
            let prefix = scheme.unicodeScalars.map(\.value)
            if token.starts(with: prefix) {
                return token.count > prefix.count ? .strong : .none
            }
        }

        // Host = everything before the first "/", ":", "?" or "#".
        let host = token.prefix { $0 != 0x2F && $0 != 0x3A && $0 != 0x3F && $0 != 0x23 }
        let labels = host.split(separator: 0x2E, omittingEmptySubsequences: false).map(Array.init)
        guard labels.count >= 2,
              labels.allSatisfy({ label in
                  !label.isEmpty && label.allSatisfy { isASCIIDigitOrLetter($0) || $0 == 0x2D }
              })
        else { return .none }

        if labels.count >= 3, labels[0] == [0x77, 0x77, 0x77] { return .strong }   // "www"
        let hasName = labels.dropLast().contains { $0.contains { (0x61...0x7A).contains($0) } }
        return hasName && topLevelDomains.contains(labels[labels.count - 1]) ? .weak : .none
    }
}
