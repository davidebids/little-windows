import Foundation

/// An additive interchange format. Restoring notes, photos and record identities
/// remains the responsibility of the full JSON backup path.
enum BookCSV {
    enum Issue: LocalizedError {
        case format, header, size

        var errorDescription: String? {
            switch self {
            case .format: "Choose a UTF-8 CSV with comma-separated columns and properly quoted text."
            case .header: "Include a Title column in the first row."
            case .size: "Choose a CSV under 5 MB with at most 10,000 books."
            }
        }
    }

    struct Preview {
        var books: [BookRecord] = []
        var similar: [BookRecord] = []
        var skipped: [String] = []
    }

    static let maxBytes = 5_000_000

    private static func escape(_ input: String) -> String {
        // Keep imported text from becoming an executable spreadsheet formula.
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = value.first, "=+-@'".contains(first) { value = "'" + value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    static func export(_ books: [BookRecord]) -> Data {
        let header = "Title,Author,ISBN,Series,Format,Language,Shelf,Copies,Favorite"
        let rows = books.map { book in
            [book.title, book.author, book.isbn, book.series, book.format, book.language,
             book.shelf.label, String(book.quantity), book.favorite ? "Yes" : "No"]
                .map(escape).joined(separator: ",")
        }
        return Data(([header] + rows).joined(separator: "\r\n").utf8)
    }

    static func preview(_ data: Data, profileID: UUID, shelf: BookShelf, existing: [BookRecord]) throws -> Preview {
        guard data.count <= maxBytes else { throw Issue.size }
        guard var text = String(data: data, encoding: .utf8) else { throw Issue.format }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        let rows = try parse(text)
        guard let first = rows.first else { throw Issue.header }
        let columns = first.map { $0.lowercased().filter { $0.isLetter || $0.isNumber } }
        guard columns.contains("title") else { throw Issue.header }
        let library = existing.filter { $0.profileID == profileID }
        let stored = Dictionary(grouping: library.filter { !$0.isbn.isEmpty }, by: \.isbn)
        var isbns = Set(stored.keys)
        var wishesToReview = Set(stored.compactMap { code, matches in
            matches.count == 1 && matches.first?.shelf == .wishlist ? code : nil
        })
        var titles = Set(library.map(\.titleKey))
        var plan = Preview()
        for (offset, row) in rows.dropFirst().enumerated() {
            let number = offset + 2
            func field(_ keys: String...) -> String {
                for key in keys {
                    guard let index = columns.firstIndex(of: key), row.indices.contains(index) else { continue }
                    var value = row[index].trimmingCharacters(in: .whitespacesAndNewlines)
                    if value.first == "'", let next = value.dropFirst().first, "=+-@'".contains(next) {
                        value.removeFirst()
                    }
                    if !value.isEmpty { return value }
                }
                return ""
            }
            let title = field("title")
            guard !title.isEmpty, row.count == columns.count else {
                plan.skipped.append("Row \(number) · Missing title or unexpected column count")
                continue
            }
            let raw = field("eanisbn13", "isbn13", "isbn", "upcisbn10", "isbn10")
            let code = BookISBN.normalized(raw) ?? ""
            let copies = field("copies", "quantity")
            let shelfName = field("shelf").lowercased().filter { !$0.isWhitespace }
            let destination = shelfName.isEmpty ? shelf : BookShelf(rawValue: shelfName)
            let book = BookRecord(
                profileID: profileID, title: title, author: field("author", "authors", "creators"),
                isbn: code, series: field("series", "group"), format: field("format", "binding"),
                language: field("language"), shelf: destination ?? shelf,
                quantity: copies.isEmpty ? 1 : Int(copies) ?? 0,
                favorite: ["yes", "true", "1"].contains(field("favorite").lowercased())
            )
            if !book.isValid || (!raw.isEmpty && code.isEmpty) || destination == nil {
                plan.skipped.append("Row \(number) · \(title) · Check ISBN, shelf or copies")
            } else if book.shelf == .owned, wishesToReview.remove(code) != nil {
                // A prior wish is not a duplicate purchase. Reuse the editor's
                // explicit matching flow without changing it during bulk import.
                plan.similar.append(book)
            } else if !code.isEmpty && isbns.contains(code) {
                plan.skipped.append("Row \(number) · \(title) · Repeated ISBN")
            } else if titles.contains(book.titleKey) {
                if !code.isEmpty { isbns.insert(code) }
                plan.similar.append(book)
            } else {
                if !code.isEmpty { isbns.insert(code) }
                titles.insert(book.titleKey)
                plan.books.append(book)
            }
        }
        return plan
    }

    // Swift treats CRLF as one Character. Newlines within quotes are field content.
    private static func parse(_ text: String) throws -> [[String]] {
        enum State { case unquoted, quoted, afterQuote }
        var state = State.unquoted
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        for character in text {
            if state == .quoted {
                if character == "\"" { state = .afterQuote }
                else { field.append(character) }
            } else if character == "\"" {
                if state == .afterQuote { field.append(character) }
                else if !field.isEmpty { throw Issue.format }
                state = .quoted
            } else if character == "," || character.isNewline {
                guard row.count < 256 else { throw Issue.format }
                row.append(field)
                field = ""
                state = .unquoted
                if character.isNewline {
                    if row.count > 1 || row.first != "" { rows.append(row) }
                    guard rows.count <= 10_001 else { throw Issue.size }
                    row = []
                }
            } else if state == .afterQuote {
                if !character.isWhitespace { throw Issue.format }
            } else {
                field.append(character)
            }
        }
        guard state != .quoted else { throw Issue.format }
        if !row.isEmpty || !field.isEmpty { rows.append(row + [field]) }
        guard rows.count <= 10_001 else { throw Issue.size }
        return rows
    }
}
