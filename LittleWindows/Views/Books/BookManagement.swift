import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct BookOrganizer: View {
    let profileID: UUID
    let books: [BookRecord]
    let shelf: BookShelf
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<UUID>()
    @State private var location = ""
    @State private var error: String?
    @State private var confirm = false
    @State private var action = Action.favorite

    private enum Action: String, CaseIterable {
        case favorite = "Add to favorites"
        case unfavorite = "Remove from favorites"
        case location = "Set location"
        case clearLocation = "Clear location"
        case received = "Mark owned"
    }

    private var actions: [Action] {
        shelf == .owned ? [.location, .clearLocation, .favorite, .unfavorite] : [.received, .favorite, .unfavorite]
    }

    var body: some View {
        List {
            Section {
                Picker("Change", selection: $action) {
                    ForEach(actions, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if action == .location {
                    TextField("Shelf or location", text: $location)
                }
            }
            Section {
                Button(selected.count == books.count ? "Deselect all" : "Select all shown") {
                    selected = selected.count == books.count ? [] : Set(books.map(\.id))
                }
                ForEach(books) { book in
                    Button {
                        if !selected.insert(book.id).inserted { selected.remove(book.id) }
                    } label: {
                        HStack {
                            Image(systemName: selected.contains(book.id) ? "checkmark.circle.fill" : "circle")
                            VStack(alignment: .leading) {
                                Text(book.title).foregroundStyle(.primary)
                                Text([book.author, book.format, book.language, book.isbn, book.location]
                                    .filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.accessibilityAddTraits(selected.contains(book.id) ? .isSelected : [])
                }
            } header: {
                Text("\(shelf.label) · \(selected.count) selected")
            }
        }
        .navigationTitle("Organize books")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") { confirm = true }
                    .disabled(selected.isEmpty || (action == .location && location.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .confirmationDialog("Apply to \(selected.count) selected?", isPresented: $confirm, titleVisibility: .visible) {
            Button(action.rawValue, action: apply)
        }
        .bookError($error)
    }

    private func apply() {
        let change: BookChange
        switch action {
        case .location: change = .location(location)
        case .clearLocation: change = .location("")
        case .received: change = .received
        case .favorite, .unfavorite: change = .favorite(action == .favorite)
        }
        do {
            try BookService.organize(books.filter { selected.contains($0.id) }, profileID: profileID, change: change, context: context)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

struct BookDuplicateReview: View {
    let profileID: UUID
    @Query private var entries: [BookEntry]
    @Environment(\.dismiss) private var dismiss

    init(profileID: UUID) {
        self.profileID = profileID
        _entries = Query(filter: #Predicate<BookEntry> { $0.profileID == profileID })
    }

    var body: some View {
        let groups = Dictionary(grouping: entries.filter { !$0.isbn.isEmpty }, by: \.isbn).filter { $0.value.count > 1 }
        List {
            if groups.isEmpty {
                ContentUnavailableView("No repeated ISBNs", systemImage: "checkmark.circle")
            } else {
                Text("Compare entries from both shelves. If you have multiple copies, update the quantity on the book you want to keep before deleting another entry.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(groups.keys.sorted(), id: \.self) { code in
                    Section("ISBN \(code)") {
                        ForEach(groups[code] ?? [], id: \.id) { entry in
                            if let book = entry.record {
                                NavigationLink {
                                    BookDetails(bookID: book.id, profileID: profileID)
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        BookTile(book: book)
                                        Text([book.shelf.label, book.location, book.notes]
                                            .filter { !$0.isEmpty }.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Review duplicates")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}

private struct BookCSVDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    let bytes: Data

    init(books: [BookRecord]) { bytes = BookCSV.export(books) }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw BookCSV.Issue.format }
        bytes = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: bytes) }
}

struct BookTransfer: View {
    let profileID: UUID
    let name: String
    let shelf: BookShelf
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var entries: [BookEntry]
    @State private var importing = false
    @State private var exporting = false
    @State private var busy = false
    @State private var preview: BookCSV.Preview?
    @State private var error: String?
    @State private var status: String?
    @State private var file: BookCSVDocument?

    init(profile: CareProfile, shelf: BookShelf) {
        let id = profile.id
        profileID = id
        name = profile.name
        self.shelf = shelf
        _entries = Query(filter: #Predicate<BookEntry> { $0.profileID == id }, sort: \.title)
    }

    var body: some View {
        List {
            if let status { Label(status, systemImage: "checkmark.circle").foregroundStyle(.green) }
            Section {
                Button("Choose CSV file", systemImage: "square.and.arrow.down") { importing = true }
                    .disabled(busy)
                if busy { ProgressView("Checking books…") }
            } header: {
                Text("Add books to \(name)")
            } footer: {
                Text("Use a UTF-8 CSV with a Title column. Optional columns include Author, ISBN, Series, Format, Language, Shelf, Copies, and Favorite. Blank shelves use \(shelf.label). Existing entries stay unchanged.")
            }
            if let plan = preview {
                Section("Review import") {
                    ForEach(BookShelf.allCases, id: \.self) { section in
                        LabeledContent(section.label, value: String(plan.books.filter { $0.shelf == section }.count))
                    }
                    DisclosureGroup("Ready to add (\(plan.books.count))") {
                        ForEach(plan.books) { book in
                            VStack(alignment: .leading) {
                                Text(book.title)
                                Text([book.shelf.label, book.author, book.isbn].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !plan.skipped.isEmpty {
                        DisclosureGroup("Skipped (\(plan.skipped.count))") {
                            ForEach(plan.skipped.indices, id: \.self) { index in Text(plan.skipped[index]).font(.footnote) }
                        }
                    }
                    Button("Add \(plan.books.count) books", action: save).disabled(plan.books.isEmpty || busy)
                    Button("Cancel import", role: .cancel) { preview = nil }
                }
            }
            Section {
                Button("Export both shelves", systemImage: "square.and.arrow.up") {
                    file = BookCSVDocument(books: entries.compactMap(\.summary))
                    exporting = true
                }.disabled(entries.isEmpty || busy)
            } footer: {
                Text("CSV excludes notes, locations, covers, and profile details. Use the JSON backup in Settings for a complete backup.")
            }
        }
        .navigationTitle("Import and export")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            switch result {
            case .failure(let issue): error = issue.localizedDescription
            case .success(let url): read(url)
            }
        }
        .fileExporter(isPresented: $exporting, document: file, contentType: .commaSeparatedText, defaultFilename: "Books.csv") { result in
            if case .failure(let issue) = result { error = issue.localizedDescription }
        }
        .bookError($error)
    }

    private func read(_ url: URL) {
        busy = true
        preview = nil
        status = nil
        let existing = entries.compactMap(\.summary)
        let profile = profileID
        let target = shelf
        Task {
            defer { busy = false }
            do {
                preview = try await Task.detached(priority: .userInitiated) {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= BookCSV.maxBytes else {
                        throw BookCSV.Issue.size
                    }
                    let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
                    return try BookCSV.preview(bytes, profileID: profile, shelf: target, existing: existing)
                }.value
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        guard let plan = preview else { return }
        do {
            try BookService.add(plan.books, profileID: profileID, context: context, requireDistinctTitles: true)
            status = "Added \(plan.books.count) books. Skipped \(plan.skipped.count)."
            preview = nil
        } catch { self.error = error.localizedDescription }
    }
}
