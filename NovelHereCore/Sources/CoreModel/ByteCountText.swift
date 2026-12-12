import Foundation

/// A size on disk as people read it in Settings → iPhone Storage: a number of kilobytes or
/// more ("0 KB", "390 KB", "1.2 GB"), never spelled out ("Zero KB") and never in bytes.
/// Every size NovelHere shows goes through it, so they all read the same.
public enum ByteCountText {
    public static func string(_ byteCount: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: max(byteCount, 0))
    }

    public static func string(_ byteCount: Int) -> String {
        string(Int64(byteCount))
    }
}
