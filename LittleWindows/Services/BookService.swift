import Foundation
import SwiftData

enum BookError: LocalizedError {
    case unavailable, invalid, duplicate, titleConflict, changed, save

    var errorDescription: String? {
        switch self {
        case .unavailable: "This profile is no longer available for books."
        case .invalid: "Check the title, ISBN, quantity, and cover."
        case .duplicate: "This ISBN is already on a shelf. Edit its copy count or move it from your wishlist."
        case .titleConflict: "A matching title appeared on a shelf. Review the stack or reopen the CSV to check for duplicates."
        case .changed: "The library changed. Reopen the book to review the latest details."
        case .save: "The books could not be saved. Please try again."
        }
    }
}

@MainActor
enum BookService {
    nonisolated static func storyTimeBooks(profileID: UUID) -> FetchDescriptor<BookEntry> {
        let shelf = BookShelf.owned.rawValue
        return FetchDescriptor(predicate: #Predicate<BookEntry> { $0.profileID == profileID && $0.shelfRaw == shelf },
                               sortBy: [SortDescriptor(\.title)])
    }

    private static func library(_ id: UUID, context: ModelContext) throws -> [BookEntry] {
        let profiles = try context.fetch(FetchDescriptor<CareProfile>(predicate: #Predicate { $0.id == id }))
        guard let profile = profiles.first, !profile.isArchived, profile.profileType != .dog else {
            throw BookError.unavailable
        }
        return try context.fetch(FetchDescriptor<BookEntry>(predicate: #Predicate { $0.profileID == id }))
    }

    static func add(_ values: [BookRecord], profileID: UUID, context: ModelContext,
                    requireDistinctTitles: Bool = false, receiving wishes: [BookRecord] = []) throws {
        let entries = try library(profileID, context: context)
        // Validate both parts of the review before mutating anything. A duplicate
        // arriving via sync must never turn an ambiguous scan into a receipt.
        let matches = Dictionary(grouping: entries, by: \.isbn)
        guard Set(wishes.map(\.id)).count == wishes.count else { throw BookError.invalid }
        let received = try wishes.map { wish -> BookEntry in
            guard wish.profileID == profileID, wish.shelf == .wishlist, !wish.isbn.isEmpty,
                  let sameISBN = matches[wish.isbn], sameISBN.count == 1,
                  let entry = sameISBN.first, entry.summary == wish else { throw BookError.changed }
            return entry
        }
        var isbns = Set(matches.keys)
        var ids = Set(entries.map(\.id))
        // A sync refresh can invalidate a CSV preview or a reviewed stack.
        // Individual additions still allow deliberately keeping different editions.
        var titles = requireDistinctTitles ? Set(entries.compactMap { $0.summary?.titleKey }) : []
        for value in values {
            guard value.profileID == profileID, value.isValid, ids.insert(value.id).inserted else {
                throw BookError.invalid
            }
            guard value.isbn.isEmpty || isbns.insert(value.isbn).inserted else { throw BookError.duplicate }
            if requireDistinctTitles, !titles.insert(value.titleKey).inserted { throw BookError.titleConflict }
        }
        let now = Date()
        for entry in received {
            entry.shelfRaw = BookShelf.owned.rawValue
            entry.updatedAt = now
        }
        for value in values { context.insert(BookEntry(value)) }
        guard PersistenceService.save(context: context) else { throw BookError.save }
    }

    static func update(_ value: BookRecord, replacing original: BookRecord, context: ModelContext) throws {
        let entries = try library(original.profileID, context: context)
        guard let entry = entries.first(where: { $0.id == original.id }), entry.record == original,
              value.id == original.id, value.profileID == original.profileID else { throw BookError.changed }
        guard value.isValid else { throw BookError.invalid }
        if !value.isbn.isEmpty, value.isbn != original.isbn, entries.contains(where: { $0.isbn == value.isbn }) {
            throw BookError.duplicate
        }
        entry.apply(value)
        entry.updatedAt = Date()
        guard PersistenceService.save(context: context) else { throw BookError.save }
    }

    static func delete(_ original: BookRecord, context: ModelContext) throws {
        let entries = try library(original.profileID, context: context)
        guard let entry = entries.first(where: { $0.id == original.id }), entry.record == original else {
            throw BookError.changed
        }
        context.delete(entry)
        guard PersistenceService.save(context: context) else { throw BookError.save }
    }
}

enum BookChange {
    case location(String)
    case favorite(Bool)
    case received
}

extension BookService {
    /// Validate the entire selection against its original summaries before changing any row.
    static func organize(_ selection: [BookRecord], profileID: UUID, change: BookChange, context: ModelContext) throws {
        guard !selection.isEmpty, Set(selection.map(\.id)).count == selection.count else { throw BookError.invalid }
        let current = Dictionary(grouping: try library(profileID, context: context), by: \.id)
        let targets = try selection.map { original -> BookEntry in
            guard original.profileID == profileID, let candidates = current[original.id],
                  candidates.count == 1, let entry = candidates.first, entry.summary == original else {
                throw BookError.changed
            }
            switch change {
            case .location where original.shelf != .owned, .received where original.shelf != .wishlist:
                throw BookError.invalid
            default: return entry
            }
        }
        let now = Date()
        for entry in targets {
            switch change {
            case .location(let value): entry.location = value.trimmingCharacters(in: .whitespacesAndNewlines)
            case .favorite(let value): entry.favorite = value
            case .received: entry.shelfRaw = BookShelf.owned.rawValue
            }
            entry.updatedAt = now
        }
        guard PersistenceService.save(context: context) else { throw BookError.save }
    }
}

/// Two caregivers may each scan the same physical copy while offline.
/// The user chooses the primary record and physical count before saving.
struct BookConsolidation: Identifiable {
    let id = UUID()
    let entries: [BookRecord]

    var suggestedCount: Int {
        entries.filter { $0.shelf == .owned }.map(\.quantity).max() ?? 1
    }

    func preview(keeping id: UUID, copies: Int) throws -> BookRecord {
        guard entries.count > 1, Set(entries.map(\.id)).count == entries.count,
              var result = entries.first(where: { $0.id == id }), !result.isbn.isEmpty,
              (1...999).contains(copies),
              entries.allSatisfy({ $0.profileID == result.profileID && $0.isbn == result.isbn && $0.isValid })
        else { throw BookError.invalid }
        var notes = [result.notes].filter { !$0.isEmpty }
        for entry in entries where entry.id != id {
            result.fillDetails(from: entry)
            if entry.shelf == .owned { result.shelf = .owned }
            if result.location.isEmpty { result.location = entry.location }
            if entry.favorite { result.favorite = true }
            if !entry.notes.isEmpty, !notes.contains(entry.notes) { notes.append(entry.notes) }
        }
        result.quantity = result.shelf == .owned ? copies : 1
        result.notes = notes.joined(separator: "\n\n")
        return result
    }
}

extension BookService {
    static func consolidate(_ group: BookConsolidation, keeping id: UUID, copies: Int, context: ModelContext) throws {
        let result = try group.preview(keeping: id, copies: copies)
        let current = try library(result.profileID, context: context).filter { $0.isbn == result.isbn }
        let expected = Dictionary(uniqueKeysWithValues: group.entries.map { ($0.id, $0) })
        guard current.count == expected.count, Set(current.map(\.id)).count == current.count,
              current.allSatisfy({ expected[$0.id] != nil && expected[$0.id] == $0.record }),
              let primary = current.first(where: { $0.id == id }) else { throw BookError.changed }
        primary.apply(result)
        primary.updatedAt = Date()
        for other in current where other.id != id { context.delete(other) }
        guard PersistenceService.save(context: context) else { throw BookError.save }
    }
}
