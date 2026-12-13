import Foundation
import Storage

// The books of a fresh install (decisions 116 and 123): the app adds its public-domain sample
// books and a tutorial once, through the library's usual import, to a library that has never
// had any (which ones, for the app's language, is the app's `AppModel.sampleBookNames`).
extension NovelHereServices {
    /// Written the first time a launch asks (`claimSampleBooks`), whatever the answer, and
    /// never removed: the samples are offered once per library.
    static let sampleBooksOffered = SettingKey<Bool>("library.sampleBooksOffered", default: false)

    /// Whether the app adds the sample books now: true only at the first launch that asks,
    /// and only when the shelf is empty then (a fresh install). That first launch writes
    /// `library.sampleBooksOffered` in every case, so no later launch adds them: not after
    /// the person deletes them, not to an install that already had books, and not twice.
    /// False when the setting or the shelf can't be read or the setting can't be written,
    /// so a failure never adds the books again later.
    public func claimSampleBooks() async -> Bool {
        let settings = database.settings
        guard let offered = try? await settings.value(for: Self.sampleBooksOffered), !offered else { return false }
        let books = await currentBooks()
        guard (try? await settings.set(true, for: Self.sampleBooksOffered)) != nil else { return false }
        return books?.isEmpty == true
    }
}
