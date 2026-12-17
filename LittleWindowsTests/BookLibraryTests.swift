import Foundation
import SwiftData
import XCTest
@testable import LittleWindows

final class BookLibraryTests: XCTestCase {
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
        XCTAssertEqual(value.wishlistLine, "Café · Sample Author · Board book · French · 9780306406157")
        XCTAssertEqual(value.titleKey, BookRecord(profileID: value.profileID, title: "CAFE!").titleKey)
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
}
