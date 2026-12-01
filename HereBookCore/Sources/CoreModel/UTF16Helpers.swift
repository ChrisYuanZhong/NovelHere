extension String {
    /// The index for a UTF-16 offset, or nil if the offset is out of bounds or falls
    /// inside a surrogate pair.
    public func index(atUTF16Offset offset: Int) -> String.Index? {
        guard offset >= 0, offset <= utf16.count else { return nil }
        let index = utf16.index(utf16.startIndex, offsetBy: offset)
        return index.samePosition(in: unicodeScalars)
    }

    /// Converts a UTF-16 offset range (as used by `TextPosition`, `Sentence`, style runs)
    /// to string indices. Nil if either end is out of bounds or inside a surrogate pair.
    public func range(forUTF16Range range: Range<Int>) -> Range<String.Index>? {
        guard let lower = index(atUTF16Offset: range.lowerBound),
              let upper = index(atUTF16Offset: range.upperBound) else { return nil }
        return lower..<upper
    }

    /// The text in a UTF-16 offset range, or nil under the same conditions as `range(forUTF16Range:)`.
    public func substring(utf16Range range: Range<Int>) -> Substring? {
        self.range(forUTF16Range: range).map { self[$0] }
    }
}
