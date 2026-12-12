import Testing
@testable import NovelHere

/// The book entity's search and the query's "current book first".
struct BookEntityTests {
    private let books = [
        BookEntity(id: "1", title: "故乡", author: "鲁迅", coverURL: nil),
        BookEntity(id: "2", title: "The Old Man and the Sea", author: "Ernest Hemingway", coverURL: nil),
        BookEntity(id: "3", title: "Untitled", author: nil, coverURL: nil),
    ]

    @Test func searchMatchesTitleOrAuthorWhateverTheCase() {
        #expect(books[0].matches("故乡"))
        #expect(books[0].matches("鲁迅"))
        #expect(books[1].matches("old man"))
        #expect(books[1].matches("HEMINGWAY"))
        #expect(!books[1].matches("鲁迅"))
        #expect(!books[2].matches("Hemingway"))
        #expect(books[2].matches(""))
    }

    @Test func theBookOpenForListeningComesFirst() {
        #expect(BookQuery.currentFirst(books, current: "3").map(\.id) == ["3", "1", "2"])
        #expect(BookQuery.currentFirst(books, current: "1").map(\.id) == ["1", "2", "3"])
        #expect(BookQuery.currentFirst(books, current: nil).map(\.id) == ["1", "2", "3"])
        #expect(BookQuery.currentFirst(books, current: "gone").map(\.id) == ["1", "2", "3"])
    }
}
