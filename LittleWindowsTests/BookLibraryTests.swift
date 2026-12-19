import Foundation
import Observation
import PDFKit
import SwiftData
import XCTest
@testable import LittleWindows

final class BookLibraryTests: XCTestCase {
    func testTypingWithinFieldsDoesNotInvalidateUnchangedEditorControls() {
        let draft = BookEditorDraft(BookRecord(profileID: UUID(), title: "A", author: "B", isbn: "9"))
        withObservationTracking {
            _ = (draft.needsTitle, draft.needsAuthor, draft.canScan, draft.code, draft.shelf, draft.favorite)
        } onChange: {
            XCTFail("Text edits with the same validation state should only update individual fields.")
        }
        draft.title += " story"
        draft.author += "ooks"
        draft.isbn += "78030"
        draft.location = "Shelf"
        draft.notes = "New note"
    }

    func testDraftKeepsEditsWhenCatalogResultsArriveAndPreservesIdentity() {
        let profile = UUID()
        let original = BookRecord(profileID: profile, title: "Original", favorite: true)
        let draft = BookEditorDraft(original)
        XCTAssertEqual(draft.record, original)
        draft.title = "  "
        XCTAssertTrue(draft.needsTitle)
        draft.title = "New title"
        draft.author = "Sample Press"
        draft.isbn = "0-306-40615-2"
        draft.series = "Bedtime"
        draft.format = "Board book"
        draft.language = "English"
        draft.location = "Top shelf"
        draft.quantity = 3
        draft.favorite = false
        draft.notes = "First edition"
        XCTAssertFalse(draft.needsTitle)
        XCTAssertFalse(draft.needsAuthor)
        XCTAssertFalse(draft.canScan)
        XCTAssertEqual(draft.code, "9780306406157")
        var merged = draft.record
        merged.fillDetails(from: BookRecord(profileID: profile, title: "Catalog", author: "Publisher",
                                            isbn: "9780306406157", cover: Data([1])))
        let updated = BookEditorDraft(merged)
        let expected = BookRecord(id: original.id, profileID: profile, title: "New title", author: "Sample Press",
                                  isbn: "9780306406157", series: "Bedtime", format: "Board book", language: "English",
                                  location: "Top shelf", notes: "First edition", quantity: 3, cover: Data([1]),
                                  createdAt: original.createdAt, updatedAt: original.updatedAt)
        XCTAssertEqual(updated.record, expected)
        updated.isbn = "  "
        XCTAssertNil(updated.code)
        XCTAssertTrue(updated.canScan)
        updated.shelf = .wishlist
        XCTAssertEqual(updated.record.shelf, .wishlist)
    }

    @MainActor
    func testShelfSnapshotCountsBothShelvesAndReflectsEdits() {
        let profile = UUID()
        let stored = BookEntry(BookRecord(profileID: profile, title: "First", isbn: "9780306406157", cover: Data([1])))
        let wish = BookEntry(BookRecord(profileID: profile, title: "Second", isbn: stored.isbn, shelf: .wishlist))
        let before = BookLibrarySnapshot([stored, wish])
        XCTAssertEqual(before.counts, [.owned: 1, .wishlist: 1])
        XCTAssertEqual(before.repeated, [stored.isbn])
        XCTAssertTrue(before.editorIndex.hasISBN(stored.isbn, excluding: stored.id, profileID: profile))
        XCTAssertNil(before.books.first?.cover)
        XCTAssertEqual(before.sources[stored.id]?.cover, Data([1]))
        wish.isbn = ""
        wish.shelfRaw = BookShelf.owned.rawValue
        let after = BookLibrarySnapshot([stored, wish])
        XCTAssertTrue(after.repeated.isEmpty)
        XCTAssertFalse(after.editorIndex.hasISBN(stored.isbn, excluding: stored.id, profileID: profile))
        XCTAssertEqual(after.counts, [.owned: 2])
        XCTAssertEqual(before.books.last?.shelf, .wishlist)
    }

    func testExportLabelsCountBookEntriesAndOnlyIncludedShelves() {
        let profile = UUID()
        let owned = BookRecord(profileID: profile, title: "Sample book", quantity: 3)
        let wish = BookRecord(profileID: profile, title: "Another title", shelf: .wishlist)
        XCTAssertEqual(BookLibraryText.count(0), "0 books")
        XCTAssertEqual(BookLibraryText.count(1), "1 book")
        XCTAssertEqual(BookLibraryText.count(2), "2 books")
        XCTAssertEqual(BookLibraryText.exportBreakdown([]), "")
        XCTAssertEqual(BookLibraryText.exportBreakdown([owned]), "Owned")
        XCTAssertEqual(BookLibraryText.exportBreakdown([wish]), "Wishlist")
        XCTAssertEqual(BookLibraryText.exportBreakdown([wish, owned]), "Owned (1) · Wishlist (1)")
    }

    @MainActor
    func testEditorIndexKeepsBothKindsOfMatchesWithoutDuplicates() {
        let id = UUID()
        let draft = BookRecord(profileID: id, title: "Café!", isbn: "9780306406157")
        let exact = BookEntry(BookRecord(profileID: id, title: "Same ISBN", isbn: draft.isbn))
        let both = BookEntry(BookRecord(profileID: id, title: "Cafe", isbn: draft.isbn))
        let wish = BookEntry(BookRecord(profileID: id, title: "CAFE", shelf: .wishlist))
        let unrelated = BookEntry(BookRecord(profileID: UUID(), title: draft.title, isbn: draft.isbn))
        let index = BookEditorIndex([wish, exact, both, BookEntry(draft), unrelated])
        XCTAssertTrue(index.hasISBN(draft.isbn, excluding: draft.id, profileID: id))
        XCTAssertFalse(index.hasISBN(nil, excluding: draft.id, profileID: id))
        XCTAssertFalse(BookEditorIndex([BookEntry(draft), unrelated]).hasISBN(draft.isbn, excluding: draft.id, profileID: id))
        XCTAssertEqual(index.matches(draft, isbn: draft.isbn).map(\.id), [exact.id, both.id, wish.id])
        XCTAssertEqual(index.matches(draft, isbn: nil).map(\.id), [wish.id, both.id])
        XCTAssertTrue(index.matches(BookRecord(profileID: id), isbn: nil).isEmpty)
        wish.title = "Different title"
        XCTAssertTrue(BookEditorIndex([wish]).matches(draft, isbn: nil).isEmpty)
    }

    func testISBNNormalizationRejectsNonBooksAndInvalidChecksums() {
        XCTAssertEqual(BookISBN.normalized("0-306-40615-2"), "9780306406157")
        XCTAssertEqual(BookISBN.normalized("0 8044 2957 x"), "9780804429573")
        XCTAssertEqual(BookISBN.normalized("9798217144952"), "9798217144952")
        for invalid in ["", "9780306406156", "0306406150", "4006381333931", "9790000000001", "X123456789"] {
            XCTAssertNil(BookISBN.normalized(invalid))
        }
    }

    func testSearchAndWishlistExcludePrivateDetailsFromText() {
        let value = BookRecord(profileID: UUID(), title: "Café", author: "Sample Author", isbn: "9780306406157",
                               series: "City", format: "Board book", language: "French", location: "Study",
                               notes: "Personal notes", shelf: .wishlist)
        XCTAssertTrue(value.matches("cafe city"))
        XCTAssertTrue(value.matches("0-306-40615-2"))
        XCTAssertTrue(value.matches("study"))
        XCTAssertFalse(value.matches("ocean"))
        let document = WishlistDocument(items: [.init(value)], profileName: "Sample Adult")
        XCTAssertEqual(document.message, "📚 Sample Adult’s Book Wishlist · 1 book\n\n1. Café\nby Sample Author\nBoard book · French\nISBN 9780306406157")
        XCTAssertEqual(value.titleKey, BookRecord(profileID: value.profileID, title: "CAFE!").titleKey)
    }

    @MainActor
    func testWishlistFormatsSeparateBooksAndPaginateWithoutPrivateFields() throws {
        let profile = UUID()
        let items = (1...6).map { number in
            WishlistDocument.Item(BookRecord(profileID: profile, title: "  Story  \n \(number) ", author: "  ",
                                              location: "Private location", notes: "Personal note", shelf: .wishlist))
        }
        XCTAssertEqual(WishlistDocument(items: [], profileName: "Sample Child").message, "")
        let short = WishlistDocument(items: Array(items.prefix(2)), profileName: "  ")
        XCTAssertEqual(short.message, "📚 Book Wishlist · 2 books\n\n1. Story 1\n\n2. Story 2")
        let wishlist = WishlistDocument(items: items, profileName: " Sample Child ")
        XCTAssertTrue(wishlist.message.hasPrefix("📚 Sample Child’s Book Wishlist · 6 books\n\n1. Story 1"))
        XCTAssertEqual(wishlist.heading, "Sample Child’s Book Wishlist")
        XCTAssertEqual(short.heading, "Book Wishlist")
        let file = wishlist.renderPDF()
        let document = try XCTUnwrap(PDFDocument(data: file.data))
        XCTAssertEqual(document.pageCount, 2)
        let text = try XCTUnwrap(document.string)
        XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 612, height: 792))
        XCTAssertTrue(text.contains("Sample Child’s Book Wishlist"))
        XCTAssertTrue(text.contains("Book Wishlist / continued"))
        XCTAssertTrue(text.contains("Little Windows book wishlist | Page 2"))
        XCTAssertTrue(text.contains("Story 1"))
        XCTAssertTrue(text.contains("Story 6"))
        XCTAssertFalse(text.contains("Private location"))
        XCTAssertFalse(text.contains("Personal note"))
        XCTAssertFalse(text.contains(profile.uuidString))
    }

    func testStackDefersTitleMatchesAndExistingISBNsToIndividualReview() {
        let profile = UUID()
        let stored = BookRecord(profileID: profile, title: "A Story!", isbn: "9780306406157")
        let edition = BookRecord(profileID: profile, title: "A story", isbn: "9780804429573")
        let exact = BookRecord(profileID: profile, title: "Catalog variant", isbn: stored.isbn)
        let new = BookRecord(profileID: profile, title: "New book", isbn: "9798217144952")
        let review = BookScanReview(stored: [stored], candidates: [edition, exact, new])
        XCTAssertEqual(review.ready, [new])
        XCTAssertEqual(review.byISBN[exact.isbn], [stored])
        XCTAssertEqual(review.byTitle[edition.titleKey]?.count, 2)
        XCTAssertTrue(BookScanReview(stored: [], candidates: [stored, edition]).ready.isEmpty)
    }

    func testCatalogUsesOnlyRequestedEdition() throws {
        let response = Data(#"{"ISBN:9780306406157":{"title":"Example","authors":[{"name":"Sample Author"}],"cover":{"medium":"https://covers.openlibrary.org/b/id/123-M.jpg"}}}"#.utf8)
        let hit = try XCTUnwrap(BookCatalog.decodeEditions(response, isbns: ["9780804429573", "9780306406157"]).first)
        XCTAssertEqual(hit.coverID, 123)
        XCTAssertEqual(hit.author, "Sample Author")
        XCTAssertTrue(try BookCatalog.decodeEditions(response, isbns: ["9780804429573"]).isEmpty)
    }

    @MainActor
    private func makeContainer() throws -> ModelContainer {
        let schema = PersistenceService.schema
        let config = ModelConfiguration(UUID().uuidString, schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    @MainActor
    func testBatchRejectsDuplicatesBeforeWritingAndScopesByProfile() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let child = CareProfile(name: "Test Child")
        let adult = CareProfile(profileType: .adult, name: "Test Adult")
        let dog = CareProfile(profileType: .dog, name: "Test Dog")
        for profile in [child, adult, dog] { context.insert(profile) }
        try context.save()
        let isbn = "9780306406157"
        let first = BookRecord(profileID: child.id, title: "Example", isbn: isbn)
        let duplicate = BookRecord(profileID: child.id, title: "Duplicate", isbn: isbn, shelf: .wishlist)
        XCTAssertThrowsError(try BookService.add([first, duplicate], profileID: child.id, context: context))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BookEntry>()), 0)
        try BookService.add([first], profileID: child.id, context: context)
        XCTAssertThrowsError(try BookService.add([duplicate], profileID: child.id, context: context))
        XCTAssertThrowsError(try BookService.add([duplicate], profileID: adult.id, context: context))
        try BookService.add([BookRecord(profileID: adult.id, title: "Example", isbn: isbn)], profileID: adult.id, context: context)
        XCTAssertThrowsError(try BookService.add([BookRecord(profileID: dog.id, title: "Example")], profileID: dog.id, context: context))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BookEntry>()), 2)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CareEvent>()), 0)
    }

    @MainActor
    func testTitleArrivingAfterPreviewBlocksEntireImportButAllowsManualEdition() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let profile = CareProfile(name: "Test Child")
        context.insert(profile)
        let csv = Data("Title,ISBN\nNew book,\nA Story,9780306406157".utf8)
        let preview = try BookCSV.preview(csv, profileID: profile.id, shelf: .owned, existing: [])
        XCTAssertEqual(preview.books.count, 2)
        let wish = BookRecord(profileID: profile.id, title: "A story!", shelf: .wishlist)
        try BookService.add([wish], profileID: profile.id, context: context)
        XCTAssertThrowsError(try BookService.add(preview.books, profileID: profile.id, context: context,
                                                 requireDistinctTitles: true))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BookEntry>()), 1)
        try BookService.add([try XCTUnwrap(preview.books.last)], profileID: profile.id, context: context)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BookEntry>()), 2)
    }

    @MainActor
    func testMoveEditAndStaleDelete() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let child = CareProfile(name: "Test Child")
        context.insert(child)
        let wish = BookRecord(profileID: child.id, title: "Handmade", notes: "Gift", shelf: .wishlist)
        try BookService.add([wish], profileID: child.id, context: context)
        var received = wish
        received.shelf = .owned
        try BookService.update(received, replacing: wish, context: context)
        let current = try XCTUnwrap(context.fetch(FetchDescriptor<BookEntry>()).first?.record)
        XCTAssertEqual(current.id, wish.id)
        XCTAssertEqual(current.notes, "Gift")
        XCTAssertEqual(current.shelf, .owned)
        XCTAssertThrowsError(try BookService.delete(wish, context: context))
        child.isArchived = true
        XCTAssertThrowsError(try BookService.delete(current, context: context))
        child.isArchived = false
        try BookService.delete(current, context: context)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BookEntry>()), 0)
    }

    @MainActor
    func testFamilyScopeAndBackupCompatibility() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let child = CareProfile(name: "Sample Child", sharingScope: .family)
        let adult = CareProfile(profileType: .adult, name: "Sample Adult")
        context.insert(child)
        context.insert(adult)
        let shared = BookRecord(profileID: child.id, title: "Shared", location: "Shelf", quantity: 2, favorite: true)
        let personal = BookRecord(profileID: adult.id, title: "Private", notes: "Hidden", shelf: .wishlist)
        context.insert(BookEntry(shared))
        context.insert(BookEntry(personal))
        try context.save()
        let family = try DataExportImportService.exportData(context: context, includeCaregiverIdentity: false, profileScope: .familyShared)
        let keys = try DataExportImportService.familySyncEntityPayloads(from: family).keys.filter { $0.hasPrefix("books|") }
        XCTAssertEqual(Array(keys), ["books|\(shared.id.uuidString)"])
        XCTAssertFalse(String(decoding: family, as: UTF8.self).contains("Hidden"))
        try DataExportImportService.importData(family, context: context, recordLocalSave: false,
                                               createRecoveryBackup: false, preservePrivateProfiles: true)
        let records = try context.fetch(FetchDescriptor<BookEntry>()).compactMap(\.record)
        XCTAssertEqual(records.count, 2)
        XCTAssertEqual(records.first { $0.id == shared.id }?.quantity, 2)
        XCTAssertEqual(records.first { $0.id == personal.id }?.notes, "Hidden")
        let full = try DataExportImportService.exportData(context: context)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: full) as? [String: Any])
        var books = try XCTUnwrap(json["books"] as? [[String: Any]])
        books[0]["profileID"] = UUID().uuidString
        json["books"] = books
        let bad = try JSONSerialization.data(withJSONObject: json)
        XCTAssertThrowsError(try DataExportImportService.validateBackupData(bad))
        json.removeValue(forKey: "books")
        json["version"] = 30
        try DataExportImportService.validateBackupData(JSONSerialization.data(withJSONObject: json))
    }

    func testPendingStackSurvivesRelaunchAndIsIsolatedByProfileAndShelf() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        let book = BookRecord(profileID: id, title: "Example", isbn: "9780306406157", cover: Data([1, 2, 3]))
        let pending = BookScanStore(profileID: id, shelf: .owned, root: root)
        let other = BookScanStore(profileID: UUID(), shelf: .owned, root: root)
        let wishes = BookScanStore(profileID: id, shelf: .wishlist, root: root)
        try pending.setCodes([book.isbn, "9780804429573"])
        try pending.resolve(book)
        let restored = BookScanStore(profileID: id, shelf: .owned, root: root)
        XCTAssertEqual(try restored.codes(), [book.isbn, "9780804429573"])
        XCTAssertEqual(restored.result(for: book.isbn)?.cover, book.cover)
        XCTAssertEqual(try wishes.codes(), [])
        try other.setCodes([book.isbn])
        XCTAssertThrowsError(try other.resolve(book))
        XCTAssertThrowsError(try pending.setCodes([book.isbn, book.isbn]))
        try pending.setCodes(["9780804429573"])
        XCTAssertNil(restored.result(for: book.isbn))
        XCTAssertThrowsError(try pending.resolve(book))
        BookScanStore.discard(profileID: id, root: root)
        XCTAssertTrue(try pending.codes().isEmpty)
        XCTAssertEqual(try other.codes(), [book.isbn])
    }

    func testCSVPreviewAcceptsExistingCatalogColumnsAndSkipsConflicts() throws {
        let id = UUID()
        let existing = BookRecord(profileID: id, title: "A Book", isbn: "9780306406157")
        let lines: [String] = [
            "\u{feff}title,creators,ean_isbn13,upc_isbn10,copies,group",
            "\"Blue, \"\"Sky\"\"\",\"A\nB\",,080442957X,2,Colors",
            "Other,Author,9780306406157,,1,",
            "a book!,Author,9798217144952,,1,",
            "Invalid,Author,123,,1,",
            "Repeat,Author,9780804429573,,1,",
            "Handmade,,,,1,"
        ]
        let data = Data(lines.joined(separator: "\r\n").utf8)
        let plan = try BookCSV.preview(data, profileID: id, shelf: .owned, existing: [existing])
        XCTAssertEqual(plan.skipped.count, 3)
        XCTAssertEqual(plan.similar.map(\.isbn), ["9798217144952"])
        XCTAssertEqual(plan.similar.first?.title, "a book!")
        XCTAssertEqual(plan.books.map(\.title), ["Blue, \"Sky\"", "Handmade"])
        XCTAssertEqual(plan.books.first?.author, "A\nB")
        XCTAssertEqual(plan.books.first?.quantity, 2)
        XCTAssertEqual(plan.books.first?.series, "Colors")
        XCTAssertEqual(plan.books.first?.isbn, "9780804429573")
        XCTAssertTrue(plan.books.allSatisfy { $0.profileID == id })
        for text in ["Author\nName", "Title\n\"Unclosed", "Title\n\"Book\"x"] {
            XCTAssertThrowsError(try BookCSV.preview(Data(text.utf8), profileID: id, shelf: .owned, existing: []))
        }
    }

    func testCSVExcludesPrivateDetailsAndEscapesFormulas() throws {
        let id = UUID()
        let book = BookRecord(profileID: id, title: "=1+1", author: "'Author", location: "Hidden room",
                              notes: "Private note", shelf: .wishlist, favorite: true)
        let data = BookCSV.export([book])
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("'=1+1"))
        XCTAssertFalse(text.contains("Hidden room"))
        XCTAssertFalse(text.contains("Private note"))
        XCTAssertFalse(text.contains(id.uuidString))
        let plan = try BookCSV.preview(data, profileID: id, shelf: .owned, existing: [])
        XCTAssertEqual(plan.books.first?.title, book.title)
        XCTAssertEqual(plan.books.first?.author, book.author)
        XCTAssertEqual(plan.books.first?.shelf, .wishlist)
        XCTAssertEqual(plan.books.first?.favorite, true)
    }

    @MainActor
    func testBulkUpdatesAreAtomicAndPreserveCoverAndNotes() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let child = CareProfile(name: "Test Child")
        let adult = CareProfile(profileType: .adult, name: "Test Adult")
        context.insert(child)
        context.insert(adult)
        let first = BookEntry(BookRecord(profileID: child.id, title: "First", notes: "Gift", cover: Data([5])))
        let second = BookEntry(BookRecord(profileID: child.id, title: "Second"))
        let other = BookEntry(BookRecord(profileID: adult.id, title: "Other"))
        [first, second, other].forEach { context.insert($0) }
        try context.save()
        let before = try [first, second].map { try XCTUnwrap($0.summary) }
        let mixed = try [first, other].map { try XCTUnwrap($0.summary) }
        XCTAssertThrowsError(try BookService.organize(mixed, profileID: child.id, change: .favorite(true), context: context))
        XCTAssertFalse(first.favorite)
        try BookService.organize(before, profileID: child.id, change: .location("Shelf"), context: context)
        XCTAssertEqual(first.location, "Shelf")
        XCTAssertEqual(second.location, "Shelf")
        XCTAssertEqual(other.location, "")
        XCTAssertEqual(first.cover, Data([5]))
        XCTAssertEqual(first.notes, "Gift")
        XCTAssertThrowsError(try BookService.organize(before, profileID: child.id, change: .favorite(true), context: context))
        XCTAssertFalse(first.favorite)
    }

    func testLinkingAnEditionRetainsTheWishAndItsPrivateDetails() throws {
        let profile = UUID()
        let wish = BookRecord(profileID: profile, title: "A Story!", format: "Board book", notes: "Gift",
                              shelf: .wishlist, favorite: true, cover: Data([7]))
        var candidate = BookRecord(profileID: profile, title: "A story", author: "Author", isbn: "0-306-40615-2",
                                   location: "Shelf", notes: "Signed", cover: Data([1]))
        let linked = try XCTUnwrap(wish.linking(candidate))
        XCTAssertEqual(linked.id, wish.id)
        XCTAssertEqual(linked.createdAt, wish.createdAt)
        XCTAssertEqual(linked.shelf, .owned)
        XCTAssertEqual(linked.isbn, "9780306406157")
        XCTAssertEqual(linked.title, wish.title)
        XCTAssertEqual(linked.author, candidate.author)
        XCTAssertEqual(linked.cover, wish.cover)
        XCTAssertEqual(linked.location, candidate.location)
        XCTAssertEqual(linked.format, wish.format)
        XCTAssertEqual(linked.notes, "Gift\n\nSigned")
        XCTAssertTrue(linked.favorite)
        candidate.isbn = "9780804429573"
        XCTAssertNil(linked.linking(candidate))
        candidate.title = "Unrelated"
        XCTAssertNil(wish.linking(candidate))
        candidate.title = wish.title
        candidate.profileID = UUID()
        XCTAssertNil(wish.linking(candidate))
    }

    func testMalformedCatalogEntryDoesNotDiscardOtherScans() throws {
        let response = Data(#"{"ISBN:9780306406157":{"authors":[]},"ISBN:9780804429573":{"title":"Second"}}"#.utf8)
        let hits = try BookCatalog.decodeEditions(response, isbns: ["9780306406157", "9780804429573"])
        XCTAssertEqual(hits.map(\.title), ["Second"])
    }

    func testFamilyBookMergePreservesIndependentChangesAndConverges() throws {
        let profile = UUID()
        let wish = BookRecord(profileID: profile, title: "A Story", shelf: .wishlist, cover: Data([1]))
        func snapshot(_ books: [BookRecord]?, shared: Bool = true) throws -> Data {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            var json: [String: Any] = [
                "profiles": shared ? [["id": profile.uuidString]] : [],
                "version": books == nil ? 30 : 31
            ]
            if let books { json["books"] = try JSONSerialization.jsonObject(with: encoder.encode(books)) }
            return try JSONSerialization.data(withJSONObject: json)
        }
        let base = try snapshot([wish])
        func merged(_ local: Data, _ remote: Data) throws -> [BookRecord] {
            let data = try DataExportImportService.mergeFamilySyncData(
                base: base, local: local, remote: remote, localChangedAt: nil, remoteChangedAt: nil
            )
            let payloads = try DataExportImportService.familySyncEntityPayloads(from: data)
            let rebuilt = try DataExportImportService.familySyncData(template: base, entityPayloads: payloads)
            struct Books: Decodable { var books: [BookRecord] }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Books.self, from: rebuilt).books
        }
        var first = wish
        first.shelf = .owned
        first.cover = nil
        first.notes = "First"
        var second = wish
        second.location = "Shelf"
        second.notes = "Second"
        second.updatedAt = first.updatedAt.addingTimeInterval(5)
        let combined = try XCTUnwrap(merged(snapshot([first]), snapshot([second])).first)
        XCTAssertEqual(combined.notes, "Second")
        XCTAssertEqual(combined.location, "Shelf")
        XCTAssertEqual(combined.shelf, .owned)
        XCTAssertNil(combined.cover)
        second.updatedAt = first.updatedAt
        XCTAssertEqual(try merged(snapshot([first]), snapshot([second])), try merged(snapshot([second]), snapshot([first])))
        XCTAssertEqual(try merged(base, snapshot(nil)).first?.id, wish.id)
        XCTAssertTrue(try merged(base, snapshot([])).isEmpty)
        let extra = BookRecord(profileID: profile, title: "Offline")
        XCTAssertTrue(try merged(snapshot([first, extra]), snapshot([], shared: false)).isEmpty)
    }

    @MainActor
    func testCombiningRepeatedScansIsAtomicAndKeepsSelectedCopyCount() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let child = CareProfile(name: "Test Child")
        let adult = CareProfile(profileType: .adult, name: "Test Adult")
        context.insert(child)
        context.insert(adult)
        let first = BookRecord(profileID: child.id, title: "First", isbn: "9780306406157",
                               notes: "Gift", shelf: .wishlist, favorite: true)
        let second = BookRecord(profileID: child.id, title: "Second", isbn: first.isbn, location: "Shelf",
                                notes: "Signed", quantity: 2, cover: Data([8]))
        let other = BookRecord(profileID: adult.id, title: "Independent", isbn: first.isbn)
        let duplicate = BookEntry(second)
        for entry in [BookEntry(first), duplicate, BookEntry(other)] { context.insert(entry) }
        try context.save()
        let group = BookConsolidation(entries: [first, second])
        XCTAssertEqual(group.suggestedCount, 2)
        let mixed = BookConsolidation(entries: [first, other])
        XCTAssertThrowsError(try BookService.consolidate(mixed, keeping: first.id, copies: 1, context: context))
        duplicate.notes = "Changed"
        try context.save()
        XCTAssertThrowsError(try BookService.consolidate(group, keeping: first.id, copies: 2, context: context))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BookEntry>()), 3)
        let refreshed = BookConsolidation(entries: [first, try XCTUnwrap(duplicate.record)])
        try BookService.consolidate(refreshed, keeping: first.id, copies: 3, context: context)
        let stored = try context.fetch(FetchDescriptor<BookEntry>()).compactMap(\.record)
        XCTAssertEqual(stored.count, 2)
        XCTAssertTrue(stored.contains(other))
        let combined = try XCTUnwrap(stored.first { $0.id == first.id })
        XCTAssertEqual(combined.title, first.title)
        XCTAssertEqual(combined.notes, "Gift\n\nChanged")
        XCTAssertEqual(combined.cover, second.cover)
        XCTAssertEqual(combined.location, second.location)
        XCTAssertTrue(combined.favorite)
        XCTAssertEqual(combined.shelf, .owned)
        XCTAssertEqual(combined.quantity, 3)
    }

    func testCSVOffersAnOwnedMatchForReviewWithoutSilentlyReplacingAWish() throws {
        let id = UUID()
        let wish = BookRecord(profileID: id, title: "A Wish", isbn: "9780306406157", notes: "Keep", shelf: .wishlist)
        let csv = Data("Title,ISBN,Shelf,Copies\nNew name,0306406152,Owned,2\nAgain,9780306406157,Owned,1".utf8)
        let plan = try BookCSV.preview(csv, profileID: id, shelf: .wishlist, existing: [wish])
        XCTAssertTrue(plan.books.isEmpty)
        XCTAssertEqual(plan.similar.count, 1)
        XCTAssertEqual(plan.skipped.count, 1)
        let linked = try XCTUnwrap(wish.linking(XCTUnwrap(plan.similar.first)))
        XCTAssertEqual(linked.id, wish.id)
        XCTAssertEqual(linked.title, wish.title)
        XCTAssertEqual(linked.notes, wish.notes)
        XCTAssertEqual(linked.quantity, 2)
        XCTAssertEqual(linked.shelf, .owned)
        let again = try BookCSV.preview(csv, profileID: id, shelf: .owned, existing: [linked])
        XCTAssertTrue(again.similar.isEmpty)
        XCTAssertEqual(again.skipped.count, 2)
    }

    func testPrintedISBNLabelsWorkInSearchAndImport() throws {
        let id = UUID()
        let book = BookRecord(profileID: id, title: "Example", isbn: "9780306406157")
        for label in ["ISBN‑13: 978‑0‑306‑40615‑7", "ISBN 9780306406157", "isbn-10: 0-306-40615-2"] {
            XCTAssertTrue(book.matches(label))
            let plan = try BookCSV.preview(Data("Title,ISBN\nExample,\(label)".utf8),
                                           profileID: id, shelf: .owned, existing: [])
            XCTAssertEqual(plan.books.first?.isbn, book.isbn)
        }
        XCTAssertNil(BookISBN.normalized("ISBN-10: 9780306406157"))
        XCTAssertNil(BookISBN.normalized("ISBN-13: 9780306406156"))
        XCTAssertNil(BookISBN.normalized("Price: 9780306406157"))
    }

    func testExplicitTitleOnlyReceiptKeepsSavedEditionAndAnnotations() throws {
        let id = UUID()
        var wish = BookRecord(profileID: id, title: "A Story!", notes: "Gift", shelf: .wishlist, favorite: true)
        var draft = BookRecord(profileID: id, title: "A story", author: "Sample Author", location: "Study")
        let linked = try XCTUnwrap(wish.linking(draft))
        XCTAssertEqual(linked.id, wish.id)
        XCTAssertEqual(linked.shelf, .owned)
        XCTAssertEqual(linked.author, draft.author)
        XCTAssertEqual(linked.notes, wish.notes)
        XCTAssertTrue(linked.favorite)
        wish.isbn = "9780306406157"
        XCTAssertEqual(wish.linking(draft)?.isbn, wish.isbn)
        draft.isbn = "invalid"
        XCTAssertNil(wish.linking(draft))
        draft.isbn = ""
        draft.title = "Something else"
        XCTAssertNil(wish.linking(draft))
    }

    @MainActor
    func testStackReceiptSkipsAmbiguousMatchesAndPreservesDetails() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let child = CareProfile(name: "Test Child")
        context.insert(child)
        let wish = BookRecord(profileID: child.id, title: "Wish", isbn: "9780306406157", notes: "Gift",
                              shelf: .wishlist, favorite: true, cover: Data([1]))
        let other = BookRecord(profileID: child.id, title: "Other", isbn: "9780804429573", shelf: .wishlist)
        var duplicate = other
        duplicate.id = UUID()
        for book in [wish, other, duplicate] { context.insert(BookEntry(book)) }
        try context.save()
        let stored = try context.fetch(FetchDescriptor<BookEntry>()).compactMap(\.summary)
        let review = BookScanReview(stored: stored, candidates: [])
        let wishes = review.matchedWishes(for: [wish.isbn, other.isbn])
        XCTAssertEqual(wishes.map(\.id), [wish.id])
        let newBook = BookRecord(profileID: child.id, title: "New", isbn: "9798217144952")
        try BookService.add([newBook], profileID: child.id, context: context,
                            requireDistinctTitles: true, receiving: wishes)
        let owned = try context.fetch(BookService.storyTimeBooks(profileID: child.id)).compactMap(\.record)
        XCTAssertEqual(owned.map(\.title), ["New", "Wish"])
        let received = try XCTUnwrap(owned.last)
        XCTAssertEqual(received.id, wish.id)
        XCTAssertEqual(received.cover, wish.cover)
        XCTAssertEqual(received.notes, wish.notes)
        XCTAssertTrue(received.favorite)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CareEvent>()), 0)
    }

    @MainActor
    func testStackReceiptIsAtomicAfterRemoteChangesOrProfileMismatch() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let child = CareProfile(name: "Sample Child")
        let adult = CareProfile(profileType: .adult, name: "Sample Adult")
        context.insert(child)
        context.insert(adult)
        let wish = BookRecord(profileID: child.id, title: "Wish", isbn: "9780306406157", shelf: .wishlist)
        let newBook = BookRecord(profileID: child.id, title: "New", isbn: "9780804429573")
        let saved = BookEntry(wish)
        context.insert(saved)
        context.insert(BookEntry(BookRecord(profileID: adult.id, title: "Private")))
        try context.save()
        XCTAssertThrowsError(try BookService.add([], profileID: adult.id, context: context, receiving: [wish]))
        XCTAssertThrowsError(try BookService.add([wish], profileID: child.id, context: context, receiving: [wish]))
        saved.notes = "Updated"
        try context.save()
        XCTAssertThrowsError(try BookService.add([newBook], profileID: child.id, context: context, receiving: [wish]))
        let reviewed = try XCTUnwrap(saved.summary)
        var conflict = wish
        conflict.id = UUID()
        context.insert(BookEntry(conflict))
        try context.save()
        XCTAssertThrowsError(try BookService.add([newBook], profileID: child.id, context: context, receiving: [reviewed]))
        XCTAssertEqual(saved.record?.shelf, .wishlist)
        XCTAssertEqual(saved.notes, "Updated")
        XCTAssertTrue(try context.fetch(BookService.storyTimeBooks(profileID: child.id)).isEmpty)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<BookEntry>()), 3)
    }
}
