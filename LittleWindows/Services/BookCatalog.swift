import Foundation
import ImageIO
import UIKit

/// Only explicit catalog actions contact the network. Saved shelves use local thumbnails.
actor BookCatalog {
    static let shared = BookCatalog()
    private let session = URLSession(configuration: .ephemeral)
    private var nextRequest = Date.distantPast

    /// One incomplete catalog entry should not discard the rest of a stack.
    private struct CatalogItem<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    private struct Search: Decodable {
        struct Work: Decodable {
            let title: String
            let author_name: [String]?
            let cover_i: Int?
        }
        let docs: [CatalogItem<Work>]
    }

    private struct Edition: Decodable {
        struct Author: Decodable { let name: String }
        struct Cover: Decodable { let medium: String? }
        let title: String
        let authors: [Author]?
        let cover: Cover?
    }

    struct Suggestion: Identifiable {
        let id = UUID()
        let title: String
        let author: String
        let isbn: String
        let coverID: Int?

        func draft(profileID: UUID, shelf: BookShelf) async -> BookRecord {
            var value = BookRecord(profileID: profileID, title: title, author: author, isbn: isbn, shelf: shelf)
            if let coverID, let data = try? await BookCatalog.shared.thumbnail(coverID) {
                value.cover = data
            }
            return value
        }
    }

    func search(_ text: String) async throws -> [Suggestion] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        if let isbn = BookISBN.normalized(query) {
            return try await editions([isbn])
        }
        let data = try await request(path: "/search.json", items: [
            .init(name: "q", value: query),
            .init(name: "fields", value: "title,author_name,cover_i"),
            .init(name: "limit", value: "15")
        ])
        // Search returns works. Choosing an arbitrary edition's ISBN would cause false matches.
        let works = try JSONDecoder().decode(Search.self, from: data).docs.compactMap(\.value)
        return works.compactMap { work in
            guard !work.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return Suggestion(title: work.title, author: work.author_name?.joined(separator: ", ") ?? "",
                              isbn: "", coverID: work.cover_i)
        }
    }

    /// Request several editions at once. Only accept matches keyed by a requested ISBN.
    func editions(_ isbns: [String]) async throws -> [Suggestion] {
        guard !isbns.isEmpty, isbns.count <= 20,
              isbns.allSatisfy({ BookISBN.normalized($0) == $0 }) else { throw BookError.invalid }
        let data = try await request(path: "/api/books", items: [
            .init(name: "bibkeys", value: isbns.map { "ISBN:" + $0 }.joined(separator: ",")),
            .init(name: "format", value: "json"),
            .init(name: "jscmd", value: "data")
        ])
        return try Self.decodeEditions(data, isbns: isbns)
    }

    static func decodeEditions(_ data: Data, isbns: [String]) throws -> [Suggestion] {
        let editions = try JSONDecoder().decode([String: CatalogItem<Edition>].self, from: data)
        return isbns.compactMap { isbn in
            guard let item = editions["ISBN:" + isbn]?.value,
                  !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let coverID = item.cover?.medium.flatMap { URL(string: $0)?.lastPathComponent }
                .flatMap { $0.split(separator: "-").first.flatMap { Int($0) } }
            return Suggestion(title: item.title, author: item.authors?.map(\.name).joined(separator: ", ") ?? "",
                              isbn: isbn, coverID: coverID)
        }
    }

    private func request(path: String, items: [URLQueryItem]) async throws -> Data {
        while nextRequest.timeIntervalSinceNow > 0 {
            try await Task.sleep(for: .seconds(max(0.01, nextRequest.timeIntervalSinceNow)))
        }
        try Task.checkCancellation()
        nextRequest = Date().addingTimeInterval(1.1)
        var url = URLComponents()
        url.scheme = "https"
        url.host = "openlibrary.org"
        url.path = path
        url.queryItems = items
        guard let endpoint = url.url else { throw URLError(.badURL) }
        return try await load(endpoint)
    }

    private func load(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("LittleWindows/1.0 (ebids.productions@gmail.com)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    private func thumbnail(_ id: Int) async throws -> Data? {
        guard id > 0, let url = URL(string: "https://covers.openlibrary.org/b/id/\(id)-M.jpg?default=false") else {
            return nil
        }
        return Self.coverData(try await load(url))
    }

    static func coverData(_ data: Data) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 384
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.72),
              jpeg.count <= 100_000 else { return nil }
        return jpeg
    }
}
