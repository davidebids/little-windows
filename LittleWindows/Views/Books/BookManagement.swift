import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum BookLibraryText {
    static func count(_ value: Int) -> String {
        value == 1 ? "1 book" : "\(value) books"
    }

    static func exportBreakdown(_ books: [BookRecord]) -> String {
        let counts = books.reduce(into: [BookShelf: Int]()) { $0[$1.shelf, default: 0] += 1 }
        return BookShelf.allCases.compactMap { shelf in
            guard let count = counts[shelf] else { return nil }
            return counts.count == 1 ? shelf.label : "\(shelf.label) (\(count))"
        }.joined(separator: " · ")
    }
}

struct BookOrganizer: View {
    let profileID: UUID
    let books: [BookRecord]
    let shelf: BookShelf
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var entries: [BookEntry]
    @State private var selected = Set<UUID>()

    init(profileID: UUID, books: [BookRecord], shelf: BookShelf) {
        self.profileID = profileID
        self.books = books
        self.shelf = shelf
        _entries = Query(filter: #Predicate<BookEntry> { $0.profileID == profileID })
    }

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
        let sources = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        List {
            Section {
                Picker(selection: $action) {
                    ForEach(actions, id: \.self) { Text($0.rawValue).tag($0) }
                } label: {
                    HStack(spacing: 10) {
                        BookSymbol(icon: "slider.horizontal.3")
                        Text("Change").font(.subheadline.weight(.medium))
                    }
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
                        HStack(spacing: 12) {
                            Image(systemName: selected.contains(book.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected.contains(book.id) ? AppTheme.accent : Color.secondary)
                            BookTile(book: sources[book.id]?.record ?? book)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("books.organize.\(book.id.uuidString)")
                    .accessibilityAddTraits(selected.contains(book.id) ? .isSelected : [])
                }
            } header: {
                AppSectionHeader(title: shelf.label, subtitle: "\(selected.count) selected")
            }
        }
        .navigationTitle("Organize books")
        .bookListStyle()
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
    @State private var combining: BookConsolidation?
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
                Text("Compare Owned and Wishlist. Combine repeated scans of one edition, or edit an incorrect ISBN.")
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
                        Button {
                            combining = BookConsolidation(entries: (groups[code] ?? []).compactMap(\.record))
                        } label: {
                            BookActionLabel(title: "Combine entries", subtitle: "Review details and copy count", icon: "arrow.triangle.merge")
                        }
                    }
                }
            }
        }
        .sheet(item: $combining) { CombineBooksView(group: $0) }
        .navigationTitle("Review duplicates")
        .bookListStyle()
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}

private struct CombineBooksView: View {
    let group: BookConsolidation
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var keeping: UUID
    @State private var copies: Int
    @State private var confirming = false
    @State private var error: String?

    init(group: BookConsolidation) {
        self.group = group
        let primary = group.entries.first { $0.shelf == .owned } ?? group.entries.first
        _keeping = State(initialValue: primary?.id ?? group.id)
        _copies = State(initialValue: group.suggestedCount)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(group.entries) { book in
                        Button {
                            keeping = book.id
                        } label: {
                            HStack {
                                Image(systemName: keeping == book.id ? "checkmark.circle.fill" : "circle")
                                VStack(alignment: .leading) {
                                    BookTile(book: book)
                                    Text([book.shelf.label, book.location, book.series, book.language, book.notes]
                                        .filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption)
                                }.foregroundStyle(.primary)
                            }
                        }.accessibilityAddTraits(keeping == book.id ? .isSelected : [])
                    }
                } header: {
                    Text("Choose the entry to keep")
                } footer: {
                    Text("The selected entry wins when details or covers differ. Missing details are filled from the others. Notes and favorites are combined.")
                }
                if let result = try? group.preview(keeping: keeping, copies: copies) {
                    Section("Combined entry · \(result.shelf.label)") {
                        BookTile(book: result)
                        if result.shelf == .owned {
                            LabeledContent("Total physical copies") { BookCopyCount(count: $copies) }
                                .labeledContentStyle(AdaptiveLabeledContentStyle())
                        }
                        if !result.location.isEmpty { LabeledContent("Location", value: result.location) }
                        if !result.series.isEmpty { LabeledContent("Series", value: result.series) }
                        if !result.language.isEmpty { LabeledContent("Language", value: result.language) }
                        if !result.notes.isEmpty { Text(result.notes) }
                        Button("Combine entries", role: .destructive) { confirming = true }
                    }
                }
            }
            .navigationTitle("Combine books")
            .bookListStyle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .confirmationDialog("Replace \(group.entries.count) entries with the combined book?",
                                isPresented: $confirming, titleVisibility: .visible) {
                Button("Combine and remove duplicates", role: .destructive) {
                    do {
                        try BookService.consolidate(group, keeping: keeping, copies: copies, context: context)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
            }
            .bookError($error)
        }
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
    @State private var reviewing: BookRecord?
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
                Button { importing = true } label: {
                    BookActionLabel(title: "Choose CSV file", subtitle: "Preview before adding books", icon: "square.and.arrow.down.fill", tint: .teal)
                }.disabled(busy)
                if busy { ProgressView("Checking books…") }
            } header: {
                AppSectionHeader(title: "Import books", subtitle: name)
            } footer: {
                Text("Use a UTF-8 CSV with a Title column. Optional columns include Author, ISBN, Series, Format, Language, Shelf, Copies, and Favorite. Blank shelves use \(shelf.label). Bulk import leaves existing entries unchanged.")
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
                    if !plan.books.isEmpty {
                        Button("Add \(BookLibraryText.count(plan.books.count))", action: save).disabled(busy)
                    }
                    Button(status == nil ? "Cancel import" : "Close preview", role: .cancel) { preview = nil }
                }
                if !plan.similar.isEmpty {
                    Section {
                        ForEach(plan.similar) { book in
                            Button { reviewing = book } label: {
                                VStack(alignment: .leading) {
                                    Text(book.title)
                                    Text([book.shelf.label, book.author, book.format, book.language, book.isbn]
                                        .filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }.disabled(!plan.books.isEmpty)
                        }
                    } header: {
                        Text("Matches to review (\(plan.similar.count))")
                    } footer: {
                        Text(plan.books.isEmpty
                             ? "Open each match to update a wish or compare editions. Existing books stay unchanged until you save."
                             : "Add the ready books first. Then you can compare these titles one by one.")
                    }
                }
            }
            let exportBooks = entries.compactMap(\.summary)
            Section {
                Button {
                    file = BookCSVDocument(books: exportBooks)
                    exporting = true
                } label: {
                    BookActionLabel(title: "Export \(BookLibraryText.count(exportBooks.count)) as CSV",
                                    subtitle: exportBooks.isEmpty ? nil : BookLibraryText.exportBreakdown(exportBooks),
                                    icon: "square.and.arrow.up.fill")
                }.disabled(exportBooks.isEmpty || busy)
            } footer: {
                Text("CSV excludes notes, locations, covers, and profile details. Use the JSON backup in Settings for a complete backup.")
            }
        }
        .navigationTitle("Import and Export")
        .bookListStyle()
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .sheet(item: $reviewing) { book in
            NavigationStack {
                BookEditor(value: book) {
                    preview?.similar.removeAll { $0.id == book.id }
                    status = "Saved the reviewed entry."
                }
            }
        }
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
            status = "Added \(BookLibraryText.count(plan.books.count)). Skipped \(plan.skipped.count)."
            if plan.similar.isEmpty { preview = nil }
            else { preview?.books = [] }
        } catch { self.error = error.localizedDescription }
    }
}
