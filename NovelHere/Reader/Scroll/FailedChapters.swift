/// The chapters that could not be read in the scrolling reader's current layout (a storage
/// error, text gone missing). The window's own joins and warms do not ask for them again, so
/// a chapter that keeps failing is not read in a loop as the text moves. A target (a jump,
/// a reveal, a new layout's place) reads one again: a failure may be passing, and if it is
/// not, the reader shows it again rather than leaving the target waiting with nothing on
/// screen. A new layout forgets them all.
struct FailedChapters: Equatable {
    private(set) var chapters: Set<Int> = []

    /// A read of the chapter failed.
    mutating func add(_ index: Int) {
        chapters.insert(index)
    }

    /// The window does not prepare the chapter.
    func refuses(_ index: Int) -> Bool {
        chapters.contains(index)
    }

    /// A target is shown in the chapter: it is read again.
    mutating func retry(_ index: Int) {
        chapters.remove(index)
    }
}
