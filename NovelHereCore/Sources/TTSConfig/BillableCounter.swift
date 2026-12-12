import Foundation

/// Estimates what Azure counts for a request: every character sent except the `<speak>` and
/// `<voice>` tags themselves, one per Unicode scalar, Chinese characters included
/// (decision 98).
///
/// Microsoft's billing page counts each Chinese character as two, but a Free (F0) key that
/// NovelHere had counted at 785,509 that way in December 2026 was still answered past its
/// 500,000, and Azure's own count is no longer shown (the Synthesized Characters metric is
/// gone). The owner's call: count each character once.
public enum BillableCounter {
    /// The count for the request `SSMLBuilder` would send for `text`: the escaped text as sent
    /// plus any express-as / lang / prosody markup (a rate adds 31, a speaking language 30).
    public static func count(text: String, config: AzureVoiceConfig) -> Int {
        count(voiceContent: SSMLBuilder.voiceContent(for: text, config: config))
    }

    /// Counts a ready-made string: one per Unicode scalar.
    public static func count(voiceContent: String) -> Int {
        voiceContent.unicodeScalars.count
    }
}
