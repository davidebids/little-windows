import PhotosUI
import SwiftData
import SwiftUI

struct BooksView: View {
    let profile: CareProfile
    @Query private var entries: [BookEntry]
    @ObservedObject private var profiles = ProfileService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var shelf = BookShelf.owned
    @State private var favorites = false
    @State private var location = ""
    @State private var format = ""
    @State private var language = ""
    @State private var pendingCount = 0
    @State private var organizing: [BookRecord] = []
    @State private var order = Order.recent
    @State private var panel: Panel?
    @AppStorage("books.listLayout") private var listLayout = false
    @Environment(\.dynamicTypeSize) private var textSize

    private enum Order: String, CaseIterable { case recent = "Recently added", title = "Title", author = "Author" }
    private enum Panel: String, Identifiable {
        case check, batch, search, manual, share, organize, duplicates, transfer
        var id: String { rawValue }
    }

    init(profile: CareProfile) {
        self.profile = profile
        let id = profile.id
        _entries = Query(filter: #Predicate<BookEntry> { $0.profileID == id }, sort: \.createdAt, order: .reverse)
    }

    private var library: [BookRecord] { entries.compactMap(\.summary) }

    var body: some View {
        let all = library
        let sources = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let matches = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? all : all.filter { $0.matches(query) }
        let books = filtered(matches)
        let otherShelf: BookShelf = shelf == .owned ? .wishlist : .owned
        let otherMatches = matches.filter { $0.shelf == otherShelf }.count
        let repeated = Set(Dictionary(grouping: all.filter { !$0.isbn.isEmpty }, by: \.isbn)
            .filter { $0.value.count > 1 }.keys)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                AppSectionHeader(title: profile.name, subtitle: profile.isSharedWithFamily ? "Family Sync profile" : "Private profile")
                Picker("Shelf", selection: $shelf) {
                    ForEach(BookShelf.allCases, id: \.self) { section in
                        Text("\(section.label) (\(all.filter { $0.shelf == section }.count))").tag(section)
                    }
                }.pickerStyle(.segmented)
                ViewThatFits(in: .horizontal) {
                    HStack { actions }
                    VStack { actions }
                }
                if !repeated.isEmpty {
                    Button {
                        panel = .duplicates
                    } label: {
                        Label("Review repeated ISBNs (\(repeated.count))", systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                    }
                }
                controls(all: all, displayed: books)
                if hasFilters {
                    Button("Clear filters · " + [location, format, language, favorites ? "Favorites" : ""]
                        .filter { !$0.isEmpty }.joined(separator: " · ")) { clearFilters() }
                        .font(.footnote)
                }
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && otherMatches > 0 {
                    Button {
                        shelf = otherShelf
                    } label: {
                        Label("Show matches in \(otherShelf.label) (\(otherMatches))", systemImage: "arrow.left.arrow.right")
                    }.font(.subheadline)
                }
                if books.isEmpty {
                    if !query.isEmpty || hasFilters {
                        ContentUnavailableView("No matching books", systemImage: "magnifyingglass", description: Text("Try another search or change your filters."))
                        Button("Show all books") { query = ""; clearFilters() }.frame(maxWidth: .infinity)
                    } else {
                        ContentUnavailableView {
                            Label(shelf == .owned ? "Build your library" : "Start a wishlist", systemImage: "books.vertical")
                        } description: {
                            Text(shelf == .owned ? "Scan your books or add a title by hand." : "Save titles you’d like and move them to Owned when they arrive.")
                        } actions: { addMenu }
                    }
                } else {
                    let rows = listLayout || textSize.isAccessibilitySize
                    LazyVGrid(columns: [GridItem(rows ? .flexible() : .adaptive(minimum: 104), spacing: 14)], alignment: .leading, spacing: 18) {
                        ForEach(books) { book in
                            NavigationLink {
                                BookDetails(bookID: book.id, profileID: profile.id)
                            } label: {
                                BookTile(book: sources[book.id]?.record ?? book, row: rows, repeated: repeated.contains(book.isbn))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }.padding()
        }
        .background(AppTheme.background)
        .navigationTitle("Books")
        .searchable(text: $query, prompt: "Title, author, ISBN, series, or location")
        .toolbar {
            if shelf == .wishlist && all.contains(where: { $0.shelf == .wishlist }) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Share wishlist", systemImage: "square.and.arrow.up") { panel = .share }
                }
            }
            ToolbarItem(placement: .topBarTrailing) { addMenu }
        }
        .onChange(of: profiles.selectedProfileID) { _, current in
            guard current != profile.id else { return }
            panel = nil
            dismiss()
        }
        .onAppear { refreshPending() }
        .onChange(of: shelf) { clearFilters(); refreshPending() }
        .sheet(item: $panel, onDismiss: { refreshPending(); organizing = [] }) { selection in
            NavigationStack {
                switch selection {
                case .check, .batch:
                    BookScanView(profileID: profile.id, shelf: shelf, batch: selection == .batch)
                case .search: BookSearch(profileID: profile.id, shelf: shelf)
                case .manual: BookEditor(value: BookRecord(profileID: profile.id, shelf: shelf))
                case .share: WishlistShare(profileID: profile.id)
                case .duplicates: BookDuplicateReview(profileID: profile.id)
                case .organize: BookOrganizer(profileID: profile.id, books: organizing, shelf: shelf)
                case .transfer: BookTransfer(profile: profile, shelf: shelf)
                }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        Button { panel = .check } label: {
            Label("Check a book", systemImage: "barcode.viewfinder").frame(maxWidth: .infinity)
        }.buttonStyle(.bordered)
        Button { panel = .batch } label: {
            Label(pendingCount == 0 ? "Scan stack" : "Resume (\(pendingCount))", systemImage: "plus.viewfinder").frame(maxWidth: .infinity)
        }.buttonStyle(.borderedProminent)
    }

    private var addMenu: some View {
        Menu {
            Button("Scan or enter ISBN", systemImage: "barcode.viewfinder") { panel = .check }
            Button("Scan stack", systemImage: "square.stack") { panel = .batch }
            Button("Search online", systemImage: "magnifyingglass") { panel = .search }
            Button("Enter manually", systemImage: "square.and.pencil") { panel = .manual }
            Divider()
            Button("Import and export CSV", systemImage: "doc.text") { panel = .transfer }
        } label: { Label("Add book", systemImage: "plus") }
    }

    private var hasFilters: Bool { favorites || !location.isEmpty || !format.isEmpty || !language.isEmpty }

    private func clearFilters() {
        favorites = false
        location = ""
        format = ""
        language = ""
    }

    private func refreshPending() {
        pendingCount = (try? BookScanStore(profileID: profile.id, shelf: shelf).codes().count) ?? 0
    }

    private func controls(all: [BookRecord], displayed: [BookRecord]) -> some View {
        let items = all.filter { $0.shelf == shelf }
        return HStack {
            Text(displayed.count == 1 ? "1 book" : "\(displayed.count) books").font(.headline)
            Spacer()
            Button { favorites.toggle() } label: {
                Label("Favorites", systemImage: favorites ? "heart.fill" : "heart")
                    .labelStyle(.iconOnly).foregroundStyle(favorites ? Color.pink : Color.secondary)
            }.accessibilityValue(favorites ? "On" : "Off")
            Menu {
                Picker("Sort", selection: $order) {
                    ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("List view", isOn: $listLayout)
                if shelf == .owned { filterMenu("Location", items.map(\.location), $location) }
                filterMenu("Format", items.map(\.format), $format)
                filterMenu("Language", items.map(\.language), $language)
            } label: {
                Label("Sort and filter", systemImage: "line.3.horizontal.decrease.circle").labelStyle(.iconOnly)
            }
            Button("Organize") {
                organizing = displayed
                panel = .organize
            }.disabled(displayed.isEmpty)
        }.controlSize(.regular)
    }

    @ViewBuilder private func filterMenu(_ title: String, _ fields: [String], _ binding: Binding<String>) -> some View {
        let options = Set(fields.filter { !$0.isEmpty }).sorted()
        if !options.isEmpty {
            Menu(title) {
                Picker(title, selection: binding) {
                    Text("All").tag("")
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }
            }
        }
    }

    private func filtered(_ all: [BookRecord]) -> [BookRecord] {
        let books = all.filter { book in
            book.shelf == shelf && (!favorites || book.favorite)
                && (location.isEmpty || location == book.location)
                && (format.isEmpty || format == book.format)
                && (language.isEmpty || language == book.language)
        }
        switch order {
        case .recent: return books
        case .title: return books.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .author: return books.sorted { $0.author.localizedStandardCompare($1.author) == .orderedAscending }
        }
    }
}

struct BookCover: View {
    let book: BookRecord
    var body: some View {
        Color.clear.aspectRatio(0.73, contentMode: .fit)
            .overlay {
                if let data = book.cover, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    let tones: [Color] = [.indigo, .teal, .orange, .purple, .pink, .blue]
                    let tone = tones[Int(book.id.uuid.0) % tones.count]
                    RoundedRectangle(cornerRadius: 6).fill(tone.gradient)
                        .overlay { Image(systemName: "book.fill").foregroundStyle(.white) }
                        .overlay(alignment: .leading) { Color.black.opacity(0.1).frame(width: 5) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .shadow(color: .black.opacity(0.12), radius: 3, y: 2)
            .accessibilityHidden(true)
    }
}

struct BookTile: View {
    let book: BookRecord
    var row = true
    var repeated = false
    var body: some View {
        let layout = row ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 7))
        layout {
            BookCover(book: book).frame(width: row ? 48 : nil)
            VStack(alignment: .leading, spacing: 3) {
                Text(book.title).font(.subheadline.weight(.semibold)).lineLimit(row ? nil : 2)
                if !book.author.isEmpty { Text(book.author).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                HStack(spacing: 5) {
                    if book.favorite { Image(systemName: "heart.fill").foregroundStyle(.pink).accessibilityLabel("Favorite") }
                    if book.quantity > 1 { Text("×\(book.quantity)") }
                    if !book.format.isEmpty { Text(book.format).lineLimit(1) }
                }.font(.caption).foregroundStyle(.secondary)
                if repeated { Label("Repeated ISBN", systemImage: "exclamationmark.triangle").font(.caption) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

struct BookDetails: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var matches: [BookEntry]
    @State private var editing: BookRecord?
    @State private var deleting: BookRecord?
    @State private var error: String?

    init(bookID: UUID, profileID: UUID) {
        _matches = Query(filter: #Predicate<BookEntry> { $0.id == bookID && $0.profileID == profileID })
    }

    var body: some View {
        Group {
            if let book = matches.first?.record {
                List {
                    VStack(spacing: 10) {
                        BookCover(book: book).frame(width: 135)
                        Text(book.title).font(.title2.bold())
                        if !book.author.isEmpty { Text(book.author).foregroundStyle(.secondary) }
                    }.multilineTextAlignment(.center).frame(maxWidth: .infinity).listRowBackground(Color.clear)
                    Section {
                        Button(book.shelf == .wishlist ? "Mark owned" : "Add another copy", systemImage: "books.vertical") {
                            var changed = book
                            if book.shelf == .wishlist { changed.shelf = .owned } else { changed.quantity += 1 }
                            update(changed, original: book)
                        }.disabled(book.quantity >= 999 && book.shelf == .owned)
                        Button(book.favorite ? "Remove favorite" : "Add to favorites", systemImage: book.favorite ? "heart.fill" : "heart") {
                            var changed = book
                            changed.favorite.toggle()
                            update(changed, original: book)
                        }
                    }
                    Section {
                        if book.shelf == .owned { LabeledContent("Copies", value: String(book.quantity)) }
                        if !book.location.isEmpty { LabeledContent("Location", value: book.location) }
                        if !book.series.isEmpty { LabeledContent("Series", value: book.series) }
                        if !book.format.isEmpty { LabeledContent("Format", value: book.format) }
                        if !book.language.isEmpty { LabeledContent("Language", value: book.language) }
                        if !book.isbn.isEmpty { LabeledContent("ISBN", value: book.isbn).textSelection(.enabled) }
                        if !book.notes.isEmpty { Text(book.notes) }
                    }
                    Button("Delete book", role: .destructive) { deleting = book }
                }.navigationTitle(book.shelf.label)
                .toolbar { Button("Edit") { editing = book } }
            } else { ContentUnavailableView("Book unavailable", systemImage: "book.closed") }
        }.navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { book in NavigationStack { BookEditor(value: book, existing: true) } }
        .confirmationDialog("Remove this entry and all its copies?", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { value in
            Button("Delete book", role: .destructive) {
                do { try BookService.delete(value, context: context); dismiss() }
                catch { self.error = error.localizedDescription }
            }
        }.bookError($error)
    }

    private func update(_ value: BookRecord, original: BookRecord) {
        do { try BookService.update(value, replacing: original, context: context) }
        catch { self.error = error.localizedDescription }
    }
}

extension View {
    func bookError(_ error: Binding<String?>) -> some View {
        alert("Books", isPresented: .init(get: { error.wrappedValue != nil }, set: { if !$0 { error.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error.wrappedValue ?? "") }
    }
}

struct BookEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var entries: [BookEntry]
    @State private var draft: BookRecord
    @State private var error: String?
    @State private var photo: PhotosPickerItem?
    @State private var loadingPhoto = false
    @State private var original: BookRecord?
    @State private var confirmEdition = false
    @State private var fetchingDetails = false
    @State private var lookupMessage: String?
    private let saved: (() -> Void)?

    init(value: BookRecord, existing: Bool = false, saved: (() -> Void)? = nil) {
        _original = State(initialValue: existing ? value : nil)
        self.saved = saved
        _draft = State(initialValue: value)
        let id = value.profileID
        _entries = Query(filter: #Predicate<BookEntry> { $0.profileID == id })
    }

    private var duplicates: [BookRecord] {
        let isbn = BookISBN.normalized(draft.isbn)
        let key = draft.titleKey
        return entries.compactMap(\.summary).filter { other in
            other.id != draft.id && (other.isbn == isbn || (!key.isEmpty && other.titleKey == key))
        }
    }

    var body: some View {
        let matches = duplicates
        let code = BookISBN.normalized(draft.isbn)
        let exactMatch = matches.contains { !$0.isbn.isEmpty && $0.isbn == code }
        let blocked = loadingPhoto || fetchingDetails || (exactMatch && original?.isbn != code)
            || draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        Form {
            if let original, original.shelf == .wishlist, draft.shelf == .owned {
                Text("Saving moves this wish to Owned and keeps its history.").font(.callout)
            }
            Section {
                Picker("Shelf", selection: $draft.shelf) {
                    ForEach(BookShelf.allCases, id: \.self) { Text($0.label).tag($0) }
                }.pickerStyle(.segmented)
                HStack {
                    BookCover(book: draft).frame(width: 62)
                    VStack(alignment: .leading) {
                        PhotosPicker(selection: $photo, matching: .images) {
                            Label("Choose cover", systemImage: "photo")
                        }.buttonStyle(.borderless)
                        if loadingPhoto { ProgressView() }
                        if draft.cover != nil {
                            Button("Remove cover", role: .destructive) {
                                photo = nil
                                draft.cover = nil
                            }.buttonStyle(.borderless)
                        }
                    }
                }
                TextField("Title (required)", text: $draft.title, axis: .vertical)
                TextField("Author", text: $draft.author)
                TextField("ISBN", text: $draft.isbn).keyboardType(.asciiCapable).autocorrectionDisabled()
            }
            if code != nil {
                Section {
                    Button("Look up missing details", systemImage: "magnifyingglass") { fetchingDetails = true }
                        .disabled(fetchingDetails || loadingPhoto)
                    if fetchingDetails { ProgressView("Looking up ISBN…") }
                    if let lookupMessage { Text(lookupMessage).font(.footnote) }
                } footer: {
                    Text("Sends this ISBN to Open Library. Existing details and covers are kept.")
                }
            }
            if !matches.isEmpty {
                Section("Already on a shelf") {
                    ForEach(matches) { match in
                        NavigationLink {
                            BookDetails(bookID: match.id, profileID: match.profileID)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(match.title).font(.headline)
                                Text([match.shelf.label, match.format, match.language, match.isbn]
                                    .filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption)
                            }
                        }
                        if original == nil, match.linking(draft) != nil {
                            Button(match.shelf == .wishlist && draft.shelf == .owned
                                   ? "Use this wish and mark owned" : "Update this saved book") {
                                guard let current = entries.first(where: { $0.id == match.id })?.record,
                                      let linked = current.linking(draft) else {
                                    error = BookError.changed.errorDescription
                                    return
                                }
                                original = current
                                draft = linked
                            }.disabled(loadingPhoto || fetchingDetails)
                        }
                    }
                    Text("For another copy of the same edition, open the saved book and adjust its quantity.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                TextField("Series", text: $draft.series)
                TextField("Format, such as board book", text: $draft.format)
                TextField("Language", text: $draft.language)
                if draft.shelf == .owned {
                    Stepper("Copies  \(draft.quantity)", value: $draft.quantity, in: 1...999)
                    TextField("Shelf or location", text: $draft.location)
                }
                Toggle("Favorite", isOn: $draft.favorite)
                TextField("Notes", text: $draft.notes, axis: .vertical).lineLimit(2...6)
            } header: {
                Text("Details")
            } footer: {
                Text("If this profile is shared, family members with access can see these details, including notes.")
            }
        }
        .navigationTitle(original == nil ? "Add book" : "Edit book")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if original == nil && !matches.isEmpty { confirmEdition = true }
                    else { save() }
                }.disabled(blocked)
            }
        }
        .confirmationDialog("A similar title is already saved. Add a separate entry?",
                            isPresented: $confirmEdition, titleVisibility: .visible) {
            Button("Add separate book", action: save)
            Button("Review matches", role: .cancel) {}
        }
        .onChange(of: code) { lookupMessage = nil }
        .task(id: fetchingDetails) {
            guard fetchingDetails else { return }
            defer { fetchingDetails = false }
            lookupMessage = nil
            guard let code else { return }
            do {
                let hits = try await BookCatalog.shared.editions([code])
                guard !Task.isCancelled, BookISBN.normalized(draft.isbn) == code else { return }
                guard let hit = hits.first else {
                    lookupMessage = "No matching edition. You can enter the details manually."
                    return
                }
                let edition = await hit.draft(profileID: draft.profileID, shelf: draft.shelf)
                guard !Task.isCancelled, BookISBN.normalized(draft.isbn) == code else { return }
                let before = draft
                draft.fillDetails(from: edition)
                lookupMessage = before == draft ? "No additional details found." : "Review the details before saving."
            } catch {
                if !Task.isCancelled { lookupMessage = "Lookup unavailable. Try again later or enter details manually." }
            }
        }
        .task(id: photo) {
            guard let photo else { return }
            loadingPhoto = true
            defer { loadingPhoto = false }
            guard let data = try? await photo.loadTransferable(type: Data.self),
                  let image = BookCatalog.coverData(data) else {
                if !Task.isCancelled { error = "Choose another cover image." }
                return
            }
            if !Task.isCancelled { draft.cover = image }
        }
        .bookError($error)
    }

    private func save() {
        var value = draft
        value.title = value.title.trimmingCharacters(in: .whitespacesAndNewlines)
        value.isbn = value.isbn.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isbn.isEmpty {
            guard let code = BookISBN.normalized(value.isbn) else {
                error = "Use a valid ISBN-10 or ISBN-13, or leave the field empty."
                return
            }
            value.isbn = code
        }
        do {
            if let original {
                try BookService.update(value, replacing: original, context: context)
            } else {
                try BookService.add([value], profileID: value.profileID, context: context)
            }
            dismiss()
            saved?()
        } catch { self.error = error.localizedDescription }
    }
}

private struct BookSearch: View {
    let profileID: UUID
    let shelf: BookShelf
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var loading = false
    @State private var results: [BookCatalog.Suggestion] = []
    @State private var message: String?
    @State private var draft: BookRecord?
    @State private var lookup: Task<Void, Never>?

    var body: some View {
        List {
            Section {
                TextField("Title, author, or ISBN", text: $text).submitLabel(.search).onSubmit(search)
                    .disabled(loading)
                    .onChange(of: text) { results = []; message = nil }
                Button("Search online", action: search).disabled(loading || text.isEmpty)
                if loading { ProgressView() }
                if let message { Text(message).foregroundStyle(.secondary) }
            } footer: {
                Text("Open Library receives your search text. Title results may cover several editions. Check the format and ISBN before saving.")
            }
            ForEach(results) { result in
                Button {
                    loading = true
                    lookup = Task {
                        let book = await result.draft(profileID: profileID, shelf: shelf)
                        if !Task.isCancelled { loading = false; draft = book }
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Text(result.title).font(.headline)
                        Text(result.author).font(.subheadline).foregroundStyle(.secondary)
                    }
                }.disabled(loading)
            }
            Button("Enter manually") {
                let isbn = BookISBN.normalized(text)
                draft = BookRecord(profileID: profileID, title: isbn == nil ? text : "", isbn: isbn ?? "", shelf: shelf)
            }.disabled(loading)
        }
        .navigationTitle("Find a book")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        .onDisappear { lookup?.cancel() }
        .sheet(item: $draft) { value in NavigationStack { BookEditor(value: value) { dismiss() } } }
    }

    private func search() {
        guard !loading, !text.isEmpty else { return }
        let input = text
        loading = true
        message = nil
        results = []
        lookup = Task {
            defer { loading = false }
            do {
                let suggestions = try await BookCatalog.shared.search(input)
                guard !Task.isCancelled else { return }
                results = suggestions
                if results.isEmpty { message = "No results. Try another search or add the book manually." }
            } catch { message = "Search unavailable. Try again later or add the book manually." }
        }
    }
}

private struct WishlistShare: View {
    @Environment(\.dismiss) private var dismiss
    @Query private var entries: [BookEntry]
    @State private var selection = Set<UUID>()

    init(profileID: UUID) {
        let shelf = BookShelf.wishlist.rawValue
        _entries = Query(filter: #Predicate<BookEntry> { $0.profileID == profileID && $0.shelfRaw == shelf }, sort: \.title)
    }

    var body: some View {
        let wishes = entries.compactMap(\.summary)
        let preview = wishes.filter { selection.contains($0.id) }.map(\.wishlistLine).joined(separator: "\n\n")
        List {
            Section {
                Button("Select all") { selection = Set(wishes.map(\.id)) }
                ForEach(wishes) { book in
                    Button {
                        if !selection.insert(book.id).inserted { selection.remove(book.id) }
                    } label: {
                        Label(book.title, systemImage: selection.contains(book.id) ? "checkmark.circle.fill" : "circle")
                    }
                }
            } footer: {
                Text("This sends a static list. Recipients get no profile access or future updates.")
            }
            if !preview.isEmpty {
                Section("Preview") {
                    Text(preview)
                    ShareLink(item: preview) { Label("Share list", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .navigationTitle("Share wishlist")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
    }
}
