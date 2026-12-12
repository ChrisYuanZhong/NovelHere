/// Who waits for each piece of work that several askers share (a chapter being read, a
/// chapter being set): the work goes on while somebody waits for it, and is given up when
/// the last asker's task was canceled. A chapter waits for the book's text replacements,
/// which have no time limit (decision 121), so work nobody wants would else never end.
///
/// An asker is quiet when what it waits for is not on its way to the screen (the paused
/// listening sentence's mark): its wait keeps the work going but is not told to the reader.
nonisolated struct Awaiters<Work: Hashable & Sendable>: Sendable {
    /// The askers of each work by token, and whether each is quiet.
    private var askers: [Work: [Int: Bool]] = [:]
    private var lastToken = 0

    /// An asker begins to wait for `work`; the token it leaves with.
    mutating func join(_ work: Work, quietly: Bool = false) -> Int {
        lastToken += 1
        askers[work, default: [:]][lastToken] = quietly
        return lastToken
    }

    /// The asker no longer waits: it has its answer, or its task was canceled. True when it
    /// still waited and nobody else does now. A second call for a token does nothing: an
    /// asker leaves once on each of the two ways.
    mutating func leave(_ work: Work, token: Int) -> Bool {
        guard askers[work]?.removeValue(forKey: token) != nil else { return false }
        guard askers[work]?.isEmpty == true else { return false }
        askers[work] = nil
        return true
    }

    /// Somebody who is not quiet waits for `work`.
    func isNoticed(_ work: Work) -> Bool {
        askers[work]?.values.contains(false) == true
    }
}
