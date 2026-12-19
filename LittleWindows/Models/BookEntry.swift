import Foundation
import SwiftData

enum BookShelf: String, CaseIterable, Codable {
    case owned, wishlist

    var label: String { self == .owned ? "Owned" : "Wishlist" }
}

enum BookISBN {
    static func normalized(_ input: String) -> String? {
        var text = input.uppercased().filter { !$0.isWhitespace && !"-‐‑–".contains($0) }
        var expectedLength: Int?
        if text.hasPrefix("ISBN") {
            text.removeFirst(4)
            // Recognize printed ISBN labels without consuming digits from a bare ISBN.
            if text.hasPrefix("13:") || (text.hasPrefix("13") && text.count == 15) {
                expectedLength = 13
                text.removeFirst(2)
            } else if text.hasPrefix("10:") || (text.hasPrefix("10") && text.count == 12) {
                expectedLength = 10
                text.removeFirst(2)
            }
            if text.first == ":" { text.removeFirst() }
        }
        if let expectedLength, text.count != expectedLength { return nil }
        let digits = text.compactMap { $0.isASCII ? $0.wholeNumberValue : nil }
        if text.count == 10 {
            guard digits.count == 10 || (digits.count == 9 && text.last == "X") else { return nil }
            let sum = digits.enumerated().reduce(0) { $0 + (10 - $1.offset) * $1.element }
            guard (sum + (text.last == "X" ? 10 : 0)) % 11 == 0 else { return nil }
            let prefix = [9, 7, 8] + digits.prefix(9)
            return prefix.map(String.init).joined() + String(checkDigit(prefix))
        }
        guard digits.count == 13, text.count == 13,
              text.hasPrefix("978") || (text.hasPrefix("979") && !text.hasPrefix("9790")),
              checkDigit(digits) == digits.last else { return nil }
        return text
    }

    private static func checkDigit(_ digits: [Int]) -> Int {
        let sum = digits.prefix(12).enumerated().reduce(0) {
            $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 1 : 3)
        }
        return (10 - sum % 10) % 10
    }
}

struct BookRecord: Codable, Identifiable, Equatable {
    var id = UUID()
    var profileID: UUID
    var title = ""
    var author = ""
    var isbn = ""
    var series = ""
    var format = ""
    var language = ""
    var location = ""
    var notes = ""
    var shelf: BookShelf = .owned
    var quantity = 1
    var favorite = false
    var cover: Data?
    var createdAt = Date()
    var updatedAt = Date()

    var isValid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        (isbn.isEmpty || BookISBN.normalized(isbn) == isbn) &&
        (1...999).contains(quantity) && (cover?.count ?? 0) <= 100_000
    }

    func matches(_ query: String) -> Bool {
        if let code = BookISBN.normalized(query) { return code == isbn }
        let fields = [title, author, isbn, series, format, language, location, notes].joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            fields.localizedStandardContains(String($0))
        }
    }

    var titleKey: String { Self.titleKey(for: title) }

    static func titleKey(for title: String) -> String {
        title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber }
    }

    /// Fill missing catalog data without replacing a custom title, cover or other edits.
    mutating func fillDetails(from edition: BookRecord) {
        guard edition.profileID == profileID, let code = BookISBN.normalized(edition.isbn),
              isbn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || BookISBN.normalized(isbn) == code else { return }
        isbn = code
        fillMissingFields(from: edition)
    }

    private mutating func fillMissingFields(from edition: BookRecord) {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { title = edition.title }
        if author.isEmpty { author = edition.author }
        if series.isEmpty { series = edition.series }
        if format.isEmpty { format = edition.format }
        if language.isEmpty { language = edition.language }
        if cover == nil { cover = edition.cover }
    }

    /// Only an explicit choice in the editor can link a scanned edition to a saved title.
    func linking(_ candidate: BookRecord) -> BookRecord? {
        guard id != candidate.id, profileID == candidate.profileID else { return nil }
        let code = BookISBN.normalized(candidate.isbn)
        let noCode = candidate.isbn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard noCode || code != nil else { return nil }
        let sameTitle = !titleKey.isEmpty && titleKey == candidate.titleKey
        guard isbn == code || (sameTitle && (isbn.isEmpty || noCode)) else { return nil }
        var result = self
        if let code { result.isbn = code }
        result.fillMissingFields(from: candidate)
        if candidate.shelf == .owned { result.shelf = .owned }
        result.favorite = favorite || candidate.favorite
        result.quantity = max(quantity, candidate.quantity)
        if result.location.isEmpty { result.location = candidate.location }
        if !candidate.notes.isEmpty && candidate.notes != notes {
            result.notes = [notes, candidate.notes].filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        return result
    }

    var wishlistLine: String {
        [title, author, format, language, isbn].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// A same-title match can be a different binding, translation, or a title-only wish.
/// Only unambiguous new editions are eligible for one-tap batch insertion.
struct BookScanReview {
    let byISBN: [String: [BookRecord]]
    let byTitle: [String: [BookRecord]]
    let ready: [BookRecord]

    /// Ambiguous ISBNs need individual review, even when both records are wishes.
    func matchedWishes(for codes: [String]) -> [BookRecord] {
        codes.compactMap { code in
            guard let matches = byISBN[code], matches.count == 1,
                  let wish = matches.first, wish.shelf == .wishlist else { return nil }
            return wish
        }
    }

    init(stored: [BookRecord], candidates: [BookRecord]) {
        let existing = Dictionary(grouping: stored.filter { !$0.isbn.isEmpty }, by: \.isbn)
        byISBN = existing
        let new = candidates.filter { existing[$0.isbn] == nil }
        let grouped = Dictionary(grouping: stored + new, by: \.titleKey)
        byTitle = grouped
        ready = new.filter { grouped[$0.titleKey]?.count == 1 }
    }
}

@Model
final class BookEntry: ProfileScopedRecord {
    var id: UUID = UUID()
    var profileID: UUID?
    var title: String = ""
    var author: String = ""
    var isbn: String = ""
    var series: String = ""
    var format: String = ""
    var language: String = ""
    var location: String = ""
    var notes: String = ""
    var shelfRaw: String = "owned"
    var quantity: Int = 1
    var favorite: Bool = false
    @Attribute(.externalStorage) var cover: Data?
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    init(_ value: BookRecord) {
        id = value.id
        profileID = value.profileID
        createdAt = value.createdAt
        apply(value)
    }

    func apply(_ value: BookRecord) {
        title = value.title
        author = value.author
        isbn = value.isbn
        series = value.series
        format = value.format
        language = value.language
        location = value.location
        notes = value.notes
        shelfRaw = value.shelf.rawValue
        quantity = value.quantity
        favorite = value.favorite
        cover = value.cover
        updatedAt = value.updatedAt
    }

    var record: BookRecord? {
        guard var value = summary else { return nil }
        value.cover = cover
        return value
    }

    // Searching, matching and counting should not fault every external cover into memory.
    var summary: BookRecord? {
        guard let profileID, let shelf = BookShelf(rawValue: shelfRaw) else { return nil }
        return BookRecord(
            id: id, profileID: profileID, title: title, author: author, isbn: isbn,
            series: series, format: format, language: language, location: location,
            notes: notes, shelf: shelf, quantity: quantity, favorite: favorite,
            createdAt: createdAt, updatedAt: updatedAt
        )
    }
}
