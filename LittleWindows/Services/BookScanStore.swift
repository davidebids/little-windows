import Foundation

/// Local drafts are separate from the synced inventory. The small queue index
/// changes on each scan. A resolved cover is written once, in its own file.
struct BookScanStore {
    let profileID: UUID
    let shelf: BookShelf
    private let root: URL

    static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "PendingBookScans", directoryHint: .isDirectory)
    }

    init(profileID: UUID, shelf: BookShelf, root: URL = Self.directory) {
        self.profileID = profileID
        self.shelf = shelf
        self.root = root
    }

    private var folder: URL {
        root.appending(path: profileID.uuidString).appending(path: shelf.rawValue, directoryHint: .isDirectory)
    }

    private var index: URL { folder.appending(path: "queue.json") }

    func codes() throws -> [String] {
        guard FileManager.default.fileExists(atPath: index.path) else { return [] }
        let codes = try JSONDecoder().decode([String].self, from: Data(contentsOf: index))
        guard Set(codes).count == codes.count, codes.allSatisfy({ BookISBN.normalized($0) == $0 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return codes
    }

    func result(for code: String) -> BookRecord? {
        guard BookISBN.normalized(code) == code,
              let bytes = try? Data(contentsOf: folder.appending(path: code)),
              let book = try? JSONDecoder().decode(BookRecord.self, from: bytes),
              book.profileID == profileID, book.shelf == shelf, book.isbn == code, book.isValid else {
            return nil
        }
        return book
    }

    func setCodes(_ codes: [String]) throws {
        let manager = FileManager.default
        if codes.isEmpty {
            if manager.fileExists(atPath: folder.path) { try manager.removeItem(at: folder) }
            return
        }
        guard codes.allSatisfy({ BookISBN.normalized($0) == $0 }), Set(codes).count == codes.count else {
            throw BookError.invalid
        }
        let previous = try self.codes()
        if !manager.fileExists(atPath: folder.path) {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            var url = folder
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try url.setResourceValues(flags)
        }
        try JSONEncoder().encode(codes).write(to: index, options: .atomic)
        for code in Set(previous).subtracting(codes) {
            let url = folder.appending(path: code)
            if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
        }
    }

    func resolve(_ book: BookRecord) throws {
        guard book.profileID == profileID, book.shelf == shelf, book.isValid,
              !book.isbn.isEmpty, try codes().contains(book.isbn) else { throw BookError.changed }
        try JSONEncoder().encode(book).write(to: folder.appending(path: book.isbn), options: .atomic)
    }

    static func discard(profileID: UUID, root: URL = directory) {
        try? FileManager.default.removeItem(at: root.appending(path: profileID.uuidString))
    }
}
