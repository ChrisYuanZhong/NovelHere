import ListeningShared
import TTSPlanning

/// Which chapter of which book: the key of `BookLibrary`'s prepared-chapter cache.
struct ChapterKey: Hashable, Sendable {
    let bookID: String
    let index: Int
}

/// What a prepared chapter is taken to hold in memory, for `BookLibrary`'s cache budget:
/// the UTF-8 bytes of its text and title, and per sentence the value itself, its TTS text
/// and its hash. An estimate, not a measurement: a Swift string of more than 15 UTF-8 bytes
/// lives in a heap block with a header; the arrays' own headers and spare capacity are left
/// out.
enum PreparedChapterCost {
    static let heapStringHeader = 32
    /// `SentenceHash.hex`: 32 ASCII digits in a heap block.
    static let hashBytes = 32 + heapStringHeader

    static func bytes(of chapter: PreparedChapter) -> Int {
        let sentences = chapter.sentences.reduce(0) { total, sentence in
            total + MemoryLayout<TTSSentence>.stride + stringBytes(sentence.ttsText)
                + (sentence.hash == nil ? 0 : hashBytes)
        }
        return stringBytes(chapter.text) + stringBytes(chapter.title) + sentences
    }

    private static func stringBytes(_ string: String) -> Int {
        let count = string.utf8.count
        return count > 15 ? count + heapStringHeader : 0
    }
}
