import PhotosUI
import SwiftData
import SwiftUI

struct BooksView: View {
    let profile: CareProfile
    @Query private var entries: [BookEntry]

    init(profile: CareProfile) {
        self.profile = profile
        let id = profile.id
        _entries = Query(filter: #Predicate<BookEntry> { $0.profileID == id }, sort: \.createdAt, order: .reverse)
    }

    var body: some View {
        // Only changes to the query or its records need a fresh library snapshot.
        BookLibraryContent(profile: profile, library: BookLibrarySnapshot(entries))
            .id(profile.id)
    }
}

struct BookLibrarySnapshot {
    let books: [BookRecord]
    let sources: [UUID: BookEntry]
    let editorIndex: BookEditorIndex
    let counts: [BookShelf: Int]
    let repeated: Set<String>

    init(_ entries: [BookEntry]) {
        editorIndex = BookEditorIndex(entries)
        books = entries.compactMap(\.summary)
        sources = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        counts = books.reduce(into: [:]) { $0[$1.shelf, default: 0] += 1 }
        var seen = Set<String>()
        repeated = books.reduce(into: []) { duplicates, book in
            if !book.isbn.isEmpty && !seen.insert(book.isbn).inserted { duplicates.insert(book.isbn) }
        }
    }
}

private struct BookLibraryContent: View {
    let profile: CareProfile
    let library: BookLibrarySnapshot
    @ObservedObject private var profiles = ProfileService.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var shelf = BookShelf.owned
    @State private var filters = Filters()
    @State private var pendingFilters = Filters()
    @State private var pendingListLayout = false
    @State private var pendingCount = 0
    @State private var organizing: Selection?
    @State private var filtering = false
    @State private var showingAdd = false
    @State private var nextPanel: Panel?
    @FocusState private var searchFocused: Bool
    private struct Selection: Identifiable {
        let id = UUID()
        let books: [BookRecord]
        let shelf: BookShelf
    }
    @State private var panel: Panel?
    @AppStorage("books.listLayout") private var listLayout = false
    @Environment(\.dynamicTypeSize) private var textSize

    private enum Order: String, CaseIterable { case recent = "Recently added", title = "Title", author = "Author" }
    private struct Filters: Equatable {
        var order = Order.recent
        var favorites = false
        var location = ""
        var format = ""
        var language = ""

        var hasCriteria: Bool { !location.isEmpty || !format.isEmpty || !language.isEmpty }
        var isActive: Bool { favorites || hasCriteria }
        mutating func clear() { self = Filters(order: order) }
    }

    private enum Panel: String, Identifiable {
        case check, batch, search, manual, share, duplicates, transfer
        var id: String { rawValue }
    }

    var body: some View {
        let all = library.books
        let sources = library.sources
        let repeated = library.repeated
        let matches = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? all : all.filter { $0.matches(query) }
        let books = filtered(matches)
        let otherShelf: BookShelf = shelf == .owned ? .wishlist : .owned
        let otherMatches = matches.filter { $0.shelf == otherShelf }.count
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !searchFocused && query.isEmpty { header }
                search
                Picker("Shelf", selection: $shelf) {
                    ForEach(BookShelf.allCases, id: \.self) { section in
                        Text("\(section.label) (\(library.counts[section, default: 0]))").tag(section)
                    }
                }.pickerStyle(.segmented)
                if !repeated.isEmpty {
                    Button {
                        panel = .duplicates
                    } label: {
                        Label("Review repeated ISBNs (\(repeated.count))", systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                    }
                }
                controls(displayed: books)
                if filters.isActive || !query.isEmpty {
                    HStack {
                        AppSectionHeader(title: BookLibraryText.count(books.count))
                        Spacer()
                        if filters.isActive {
                            Button("Clear filters") { filters.clear() }.font(.subheadline)
                        }
                    }
                }
                if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && otherMatches > 0 {
                    Button {
                        shelf = otherShelf
                    } label: {
                        Label("Show matches in \(otherShelf.label) (\(otherMatches))", systemImage: "arrow.left.arrow.right")
                    }.font(.subheadline)
                }
                if books.isEmpty {
                    if !query.isEmpty || filters.isActive {
                        ContentUnavailableView("No matching books", systemImage: "magnifyingglass", description: Text("Try another search or change your filters."))
                        Button("Show all books") { query = ""; filters.clear() }.frame(maxWidth: .infinity)
                    } else {
                        ContentUnavailableView {
                            Label(shelf == .owned ? "Build your library" : "Start a wishlist", systemImage: "books.vertical")
                        } description: {
                            Text(shelf == .owned ? "Scan your books or add a title by hand." : "Save titles you’d like and move them to Owned when they arrive.")
                        } actions: { addMenu }
                    }
                } else if listLayout || textSize.isAccessibilitySize {
                    LazyVStack(spacing: 10) {
                        ForEach(books) { book in
                            NavigationLink(value: CareNavigationRoute.book(profileID: profile.id, bookID: book.id)) {
                                HStack {
                                    BookTile(book: book, source: sources[book.id], repeated: repeated.contains(book.isbn))
                                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                                }.padding(12).appSurface(cornerRadius: 16)
                            }.buttonStyle(.plain)
                        }
                    }
                } else {
                    BookshelfView(books: books, sources: sources, repeated: repeated)
                }
            }.padding()
        }
        .background(AppTheme.background)
        .navigationTitle("Books")
        .navigationBarTitleDisplayMode(.inline)
        .tint(AppTheme.accent)
        .scrollDismissesKeyboard(.interactively)
        .appActionSheet(isPresented: $showingAdd, title: "Add a book", message: "\(profile.name) · \(shelf.label)",
                        systemImage: "books.vertical.fill", options: addOptions, onDismiss: {
            if let nextPanel { panel = nextPanel; self.nextPanel = nil }
        })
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
            nextPanel = nil
            showingAdd = false
            filtering = false
            organizing = nil
            panel = nil
            dismiss()
        }
        .onAppear { refreshPending() }
        .onChange(of: shelf) { filters.clear(); refreshPending() }
        .sheet(isPresented: $filtering, onDismiss: applyFilters) {
            FilterSheet(shelf: shelf, books: library.books, filters: $pendingFilters, listLayout: $pendingListLayout)
        }
        .sheet(item: $organizing) { selection in
            NavigationStack {
                BookOrganizer(profileID: profile.id, books: selection.books, shelf: selection.shelf, sources: sources)
            }
        }
        .sheet(item: $panel, onDismiss: refreshPending) { selection in
            NavigationStack {
                switch selection {
                case .check, .batch:
                    BookScanView(profileID: profile.id, shelf: shelf, batch: selection == .batch)
                case .search: BookSearch(profileID: profile.id, shelf: shelf)
                case .manual:
                    BookEditorForm(value: BookRecord(profileID: profile.id, shelf: shelf), existing: false,
                                   fromCatalog: false, index: library.editorIndex, saved: nil, focusTitle: true)
                case .share: WishlistShare(profileID: profile.id)
                case .duplicates: BookDuplicateReview(profileID: profile.id)
                case .transfer: BookTransfer(profile: profile, shelf: shelf)
                }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                BookSymbol(icon: "books.vertical.fill", size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(profile.name)’s Library").font(.title3.bold())
                    Label(profile.isSharedWithFamily ? "Family Sync profile" : "Private profile",
                          systemImage: profile.isSharedWithFamily ? "person.2.fill" : "lock.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            Divider()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4),
                                     count: textSize.isAccessibilitySize ? 2 : 4), spacing: 10) {
                shortcut("Check a book", "barcode.viewfinder", .teal, .check)
                shortcut(pendingCount == 0 ? "Scan stack" : "Resume (\(pendingCount))",
                         "square.stack.3d.up.fill", .indigo, .batch)
                shortcut("Find online", "globe", .blue, .search)
                shortcut("Manual", "square.and.pencil", .orange, .manual)
            }
        }
        .padding(14)
        .background(
            LinearGradient(colors: [AppTheme.accent.opacity(0.11), .clear, Color.orange.opacity(0.07)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 22)
        )
        .appSurface()
    }

    private func shortcut(_ title: String, _ icon: String, _ color: Color, _ target: Panel) -> some View {
        Button { panel = target } label: {
            QuickActionButtonLabel(title: title, icon: icon, color: color, minimumHeight: 64)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private var search: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Title, author, ISBN, or location", text: $query)
                .font(.subheadline)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .accessibilityLabel("Search books")
            if searchFocused || !query.isEmpty {
                Button { query = ""; searchFocused = false } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }.accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 13).frame(minHeight: 44)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(AppTheme.line, lineWidth: 0.5) }
    }

    private var addMenu: some View {
        Button("Add book", systemImage: "plus") { showingAdd = true }
    }

    private var addOptions: [AppActionSheetOption] {
        [
            .init(title: "Scan or enter ISBN", subtitle: "Check Owned and Wishlist before adding", systemImage: "barcode.viewfinder", tint: .teal) { nextPanel = .check },
            .init(title: pendingCount > 0 ? "Resume stack (\(pendingCount))" : "Scan stack",
                  subtitle: "Review several books together", systemImage: "square.stack.3d.up.fill") { nextPanel = .batch },
            .init(title: "Search online", subtitle: "Find a title, author, or ISBN", systemImage: "globe", tint: .blue) { nextPanel = .search },
            .init(title: "Enter manually", subtitle: "Add a title without a barcode", systemImage: "square.and.pencil", tint: .orange) { nextPanel = .manual },
            .init(title: "Import and Export CSV", subtitle: "Transfer a collection", systemImage: "doc.text.fill", tint: .green) { nextPanel = .transfer }
        ]
    }

    // Rebuild the shelf once after Done or a swipe, outside the switch animation.
    private func applyFilters() {
        if let selected = profiles.selectedProfileID, selected != profile.id { return }
        if filters != pendingFilters { filters = pendingFilters }
        if listLayout != pendingListLayout { listLayout = pendingListLayout }
    }

    private func refreshPending() {
        pendingCount = (try? BookScanStore(profileID: profile.id, shelf: shelf).codes().count) ?? 0
    }

    private func controls(displayed: [BookRecord]) -> some View {
        let stacked = textSize >= .xxLarge
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            shelfAction("Favorites", icon: filters.favorites ? "heart.fill" : "heart", tint: .pink, active: filters.favorites) {
                filters.favorites.toggle()
            }
            .accessibilityValue(filters.favorites ? "On" : "Off")
            shelfAction("Filter", icon: "slider.horizontal.3", tint: AppTheme.accent, active: filters.hasCriteria) {
                pendingFilters = filters
                pendingListLayout = listLayout
                filtering = true
            }
            .accessibilityLabel("Sort and filter")
            .accessibilityValue([filters.location, filters.format, filters.language].filter { !$0.isEmpty }.joined(separator: ", "))
            shelfAction("Organize", icon: "checklist", tint: .teal) {
                organizing = Selection(books: displayed, shelf: shelf)
            }
            .disabled(displayed.isEmpty)
            .opacity(displayed.isEmpty ? 0.5 : 1)
        }
    }

    private func shelfAction(_ title: String, icon: String, tint: Color, active: Bool = false,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(tint)
                Text(title).foregroundStyle(.primary)
            }
            .font(.subheadline.weight(.semibold))
            .minimumScaleFactor(0.85)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(active ? tint.opacity(0.13) : AppTheme.surface, in: Capsule())
            .overlay { Capsule().strokeBorder(active ? tint.opacity(0.5) : AppTheme.line, lineWidth: 1) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private struct FilterSheet: View {
        let shelf: BookShelf
        let locations: [String]
        let formats: [String]
        let languages: [String]
        @Binding var filters: Filters
        @Binding var listLayout: Bool
        @Environment(\.dismiss) private var dismiss
        @Environment(\.dynamicTypeSize) private var textSize

        init(shelf: BookShelf, books: [BookRecord], filters: Binding<Filters>, listLayout: Binding<Bool>) {
            self.shelf = shelf
            _filters = filters
            _listLayout = listLayout
            let items = books.filter { $0.shelf == shelf }
            func options(_ key: KeyPath<BookRecord, String>) -> [String] {
                Set(items.lazy.map { $0[keyPath: key] }.filter { !$0.isEmpty }).sorted()
            }
            locations = shelf == .owned ? options(\.location) : []
            formats = options(\.format)
            languages = options(\.language)
        }

        var body: some View {
            NavigationStack {
                List {
                    Section {
                        Picker("Sort by", selection: $filters.order) {
                            ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } header: { AppSectionHeader(title: "Sort by") }
                    Section {
                        Toggle("List view", isOn: $listLayout)
                        if shelf == .owned { filterRow("Location", locations, $filters.location) }
                        filterRow("Format", formats, $filters.format)
                        filterRow("Language", languages, $filters.language)
                    } header: { AppSectionHeader(title: shelf.label) }
                    if filters.isActive { Button("Clear filters") { filters.clear() } }
                }
                .bookListStyle()
                .navigationTitle("Sort and filter")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
            }
            .presentationDetents(textSize.isAccessibilitySize ? [.large] : [.height(520), .large])
            .presentationDragIndicator(.visible)
        }

        @ViewBuilder private func filterRow(_ title: String, _ options: [String], _ binding: Binding<String>) -> some View {
            if !options.isEmpty || !binding.wrappedValue.isEmpty {
                Picker(title, selection: binding) {
                    Text("All").tag("")
                    ForEach(options, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.navigationLink)
            }
        }
    }

    private func filtered(_ all: [BookRecord]) -> [BookRecord] {
        let books = all.filter { book in
            book.shelf == shelf && (!filters.favorites || book.favorite)
                && (filters.location.isEmpty || filters.location == book.location)
                && (filters.format.isEmpty || filters.format == book.format)
                && (filters.language.isEmpty || filters.language == book.language)
        }
        switch filters.order {
        case .recent: return books
        case .title: return books.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .author: return books.sorted { $0.author.localizedStandardCompare($1.author) == .orderedAscending }
        }
    }
}

struct BookSymbol: View {
    let icon: String
    var tint: Color = AppTheme.accent
    var size: CGFloat = 36

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.31))
            .accessibilityHidden(true)
    }
}

struct BookActionLabel: View {
    let title: String
    var subtitle: String? = nil
    let icon: String
    var tint: Color = AppTheme.accent

    var body: some View {
        HStack(spacing: 11) {
            BookSymbol(icon: icon, tint: tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(Color.secondary) }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3).contentShape(Rectangle())
    }
}

extension View {
    func bookListStyle() -> some View {
        listSectionSpacing(16)
            .scrollContentBackground(.hidden)
            .background(AppTheme.background)
            .tint(AppTheme.accent)
            .navigationBarTitleDisplayMode(.inline)
    }

    func bookCardRow() -> some View {
        padding(16).appSurface().listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

private struct BookShelfStatus: View {
    let shelf: BookShelf
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let owned = shelf == .owned
        let ink = owned
            ? (scheme == .dark ? Color.mint : Color(red: 0.02, green: 0.41, blue: 0.24))
            : (scheme == .dark ? Color(red: 0.75, green: 0.74, blue: 1) : Color.indigo)
        HStack(spacing: 5) {
            Image(systemName: owned ? "checkmark.circle.fill" : "bookmark.fill")
                .accessibilityHidden(true)
            Text(owned ? "Already owned" : "On wishlist")
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(ink)
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background((owned ? Color.green : .indigo).opacity(0.13), in: Capsule())
    }
}

struct BookTile: View {
    let book: BookRecord
    var source: BookEntry? = nil
    var repeated = false
    var showsShelfStatus = false
    var body: some View {
        HStack(spacing: 12) {
            BookCover(book: book, source: source).equatable().frame(width: showsShelfStatus ? 68 : 48)
            VStack(alignment: .leading, spacing: 3) {
                if showsShelfStatus { BookShelfStatus(shelf: book.shelf).padding(.bottom, 3) }
                Text(book.title).font(.subheadline.weight(.semibold))
                if !book.author.isEmpty { Text(book.author).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                HStack(spacing: 5) {
                    if book.favorite { Image(systemName: "heart.fill").foregroundStyle(.pink).accessibilityLabel("Favorite") }
                    if book.quantity > 1 { Text("×\(book.quantity)") }
                    if !book.format.isEmpty { Text(book.format).lineLimit(1) }
                    if !book.location.isEmpty {
                        Image(systemName: "mappin")
                        Text(book.location).lineLimit(1)
                    }
                }.font(.caption).foregroundStyle(.secondary)
                if repeated { Label("Repeated ISBN", systemImage: "exclamationmark.triangle").font(.caption) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}

struct BookDetails: View {
    @Environment(\.dynamicTypeSize) private var textSize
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
                    VStack(alignment: .leading, spacing: 16) {
                        let layout = textSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                            : AnyLayout(HStackLayout(alignment: .center, spacing: 18))
                        layout {
                            BookCover(book: book).frame(width: 110)
                            VStack(alignment: .leading, spacing: 7) {
                                HStack(spacing: 5) {
                                    Image(systemName: book.shelf == .owned ? "books.vertical.fill" : "bookmark.fill")
                                    Text(book.shelf.label)
                                }.font(.caption.weight(.semibold)).foregroundStyle(AppTheme.accent)
                                Text(book.title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                                if !book.author.isEmpty { Text(book.author).font(.subheadline).foregroundStyle(.secondary) }
                                if !book.format.isEmpty { Text(book.format).font(.caption).foregroundStyle(.secondary) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Divider()
                        HStack(spacing: 12) {
                            Button {
                                var changed = book
                                if book.shelf == .wishlist { changed.shelf = .owned } else { changed.quantity += 1 }
                                update(changed, original: book)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: book.shelf == .wishlist ? "checkmark.circle.fill" : "plus.circle.fill")
                                        .symbolRenderingMode(.monochrome)
                                        .accessibilityHidden(true)
                                    Text(book.shelf == .wishlist ? "Mark owned" : "Add another copy")
                                        .multilineTextAlignment(.center)
                                }
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 30)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(AppTheme.accent)
                            .disabled(book.quantity >= 999 && book.shelf == .owned)
                            BookFavoriteButton(favorite: book.favorite) {
                                var changed = book
                                changed.favorite.toggle()
                                update(changed, original: book)
                            }
                        }
                    }.bookCardRow()
                    if book.shelf == .owned || ![book.location, book.series, book.language, book.isbn].allSatisfy(\.isEmpty) {
                        Section {
                            if book.shelf == .owned { detail("Copies", String(book.quantity), "books.vertical.fill", .indigo) }
                            if !book.location.isEmpty { detail("Location", book.location, "mappin.and.ellipse", .teal) }
                            if !book.series.isEmpty { detail("Series", book.series, "square.stack.fill", .orange) }
                            if !book.language.isEmpty { detail("Language", book.language, "globe", .blue) }
                            if !book.isbn.isEmpty { detail("ISBN", book.isbn, "barcode", .secondary).textSelection(.enabled) }
                        } header: { AppSectionHeader(title: "Book details") }
                    }
                    if !book.notes.isEmpty {
                        Section { Text(book.notes) } header: { AppSectionHeader(title: "Notes") }
                    }
                    Section {
                        Button("Delete book", systemImage: "trash", role: .destructive) { deleting = book }
                            .tint(.red)
                    }
                }.bookListStyle().navigationTitle("Book details")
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

    private func detail(_ label: String, _ value: String, _ icon: String, _ tint: Color) -> some View {
        LabeledContent {
            Text(value).font(.subheadline)
        } label: {
            HStack {
                Image(systemName: icon).foregroundStyle(tint).frame(width: 24)
                Text(label).font(.subheadline.weight(.medium))
            }
        }.labeledContentStyle(AdaptiveLabeledContentStyle()).padding(.vertical, 3)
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

private struct BookFavoriteButton: View {
    let favorite: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: favorite ? "heart.fill" : "heart")
                .font(.title3).frame(width: 44, height: 44)
                .background(.pink.opacity(0.11), in: Circle())
        }
        .buttonStyle(.plain).foregroundStyle(.pink)
        .accessibilityLabel(favorite ? "Remove favorite" : "Add to favorites")
    }
}

struct BookCopyCount: View {
    @Binding var count: Int

    var body: some View {
        HStack(spacing: 0) {
            control("minus", "Remove a copy", -1)
            Text(count, format: .number)
                .font(.body.weight(.semibold).monospacedDigit())
                .frame(minWidth: 32)
            control("plus", "Add a copy", 1)
        }
        .background(AppTheme.accent.opacity(0.09), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Copies")
        .accessibilityValue(String(count))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: count = min(999, count + 1)
            case .decrement: count = max(1, count - 1)
            @unknown default: break
            }
        }
    }

    private func control(_ symbol: String, _ label: String, _ delta: Int) -> some View {
        Button { count += delta } label: {
            Image(systemName: symbol)
                .font(.subheadline.bold())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(!(1...999).contains(count + delta))
        .accessibilityLabel(label)
    }
}

/// Keep the live SwiftData query outside the form. Typing only checks the
/// two matching buckets, without copying notes or reading unrelated covers.
struct BookEditorIndex {
    private var byISBN: [String: [BookEntry]] = [:]
    private var byTitle: [String: [BookEntry]] = [:]

    init(_ entries: [BookEntry]) {
        for entry in entries {
            let code = entry.isbn
            if !code.isEmpty { byISBN[code, default: []].append(entry) }
            let key = BookRecord.titleKey(for: entry.title)
            if !key.isEmpty { byTitle[key, default: []].append(entry) }
        }
    }

    func hasISBN(_ code: String?, excluding id: UUID, profileID: UUID) -> Bool {
        guard let code else { return false }
        return byISBN[code]?.contains { $0.id != id && $0.profileID == profileID } == true
    }

    func matches(_ draft: BookRecord, isbn: String?) -> [BookEntry] {
        matches(titleKey: draft.titleKey, isbn: isbn, excluding: draft.id, profileID: draft.profileID)
    }

    func matches(titleKey: String, isbn: String?, excluding id: UUID, profileID: UUID) -> [BookEntry] {
        let exact = isbn.flatMap { byISBN[$0] } ?? []
        let titles = byTitle[titleKey] ?? []
        let candidates = exact + titles.filter { $0.isbn != isbn }
        return candidates.filter { $0.id != id && $0.profileID == profileID }
    }
}

struct BookEditor: View {
    @Query private var entries: [BookEntry]
    private let value: BookRecord
    private let existing: Bool
    private let fromCatalog: Bool
    private let saved: (() -> Void)?

    init(value: BookRecord, existing: Bool = false, fromCatalog: Bool = false, saved: (() -> Void)? = nil) {
        self.value = value
        self.existing = existing
        self.fromCatalog = fromCatalog
        self.saved = saved
        let id = value.profileID
        _entries = Query(filter: #Predicate<BookEntry> { $0.profileID == id })
    }

    var body: some View {
        BookEditorForm(value: value, existing: existing, fromCatalog: fromCatalog,
                       index: BookEditorIndex(entries), saved: saved)
    }
}

// Keep each editable field independently observable. A full record is only
// needed to save, merge, or link a candidate, never to lay out the form.
@Observable
final class BookEditorDraft {
    private let original: BookRecord
    var title: String {
        didSet {
            let empty = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if needsTitle != empty { needsTitle = empty }
        }
    }
    var author: String {
        didSet { if needsAuthor != author.isEmpty { needsAuthor = author.isEmpty } }
    }
    var isbn: String {
        didSet {
            let normalized = BookISBN.normalized(isbn)
            if code != normalized { code = normalized }
            let empty = isbn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if canScan != empty { canScan = empty }
        }
    }
    var series: String
    var format: String
    var language: String
    var location: String
    var notes: String
    var favorite: Bool
    var quantity: Int
    var shelf: BookShelf
    var cover: Data?
    private(set) var needsTitle: Bool
    private(set) var needsAuthor: Bool
    private(set) var canScan: Bool
    private(set) var code: String?

    init(_ book: BookRecord) {
        original = book
        title = book.title
        author = book.author
        isbn = book.isbn
        series = book.series
        format = book.format
        language = book.language
        location = book.location
        notes = book.notes
        favorite = book.favorite
        quantity = book.quantity
        shelf = book.shelf
        cover = book.cover
        needsTitle = book.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        needsAuthor = book.author.isEmpty
        canScan = book.isbn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        code = BookISBN.normalized(book.isbn)
    }

    var initialTitle: String { original.title }
    var id: UUID { original.id }
    var profileID: UUID { original.profileID }

    var record: BookRecord {
        var value = original
        value.title = title
        value.author = author
        value.isbn = isbn
        value.series = series
        value.format = format
        value.language = language
        value.location = location
        value.notes = notes
        value.favorite = favorite
        value.quantity = quantity
        value.shelf = shelf
        value.cover = cover
        return value
    }
}

private struct BookEditorCover: View {
    let draft: BookEditorDraft
    @State private var previewTitle: String

    init(draft: BookEditorDraft) {
        self.draft = draft
        _previewTitle = State(initialValue: draft.initialTitle)
    }

    var body: some View {
        let title = draft.cover == nil ? draft.title : ""
        BookCover(book: BookRecord(id: draft.id, profileID: draft.profileID, title: previewTitle, cover: draft.cover))
            .equatable()
            .frame(width: 76)
            .task(id: title) {
                guard title != previewTitle else { return }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                previewTitle = title
            }
    }
}

private struct BookEditorForm: View {
    let index: BookEditorIndex
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @FocusState private var titleFocused: Bool
    @State private var focusOnOpen: Bool
    @State private var draft: BookEditorDraft
    @State private var error: String?
    @State private var photo: PhotosPickerItem?
    @State private var loadingPhoto = false
    @State private var original: BookRecord?
    @State private var confirmEdition = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var lookupISBN: String?
    @State private var resolvedISBN: String?
    private var fetchingDetails: Bool { lookupISBN != nil }
    @State private var scanningISBN = false
    @State private var customFormat = false
    @State private var showingFormats = false
    private static let formats: [(title: String, icon: String, tint: Color)] = [
        ("Board book", "square.stack.3d.up.fill", .indigo),
        ("Hardcover", "book.closed.fill", .blue),
        ("Paperback", "book.fill", .teal),
        ("Cloth book", "tshirt.fill", .pink),
        ("Bath book", "drop.fill", .cyan),
        ("Spiral-bound", "book.pages.fill", .orange),
        ("E-book", "ipad", .purple),
        ("Audiobook", "headphones", .green)
    ]
    @State private var lookupMessage: String?
    private let saved: (() -> Void)?

    init(value: BookRecord, existing: Bool, fromCatalog: Bool, index: BookEditorIndex, saved: (() -> Void)?,
         focusTitle: Bool = false) {
        _focusOnOpen = State(initialValue: focusTitle)
        self.index = index
        _original = State(initialValue: existing ? value : nil)
        _resolvedISBN = State(initialValue: fromCatalog ? BookISBN.normalized(value.isbn) : nil)
        self.saved = saved
        _draft = State(initialValue: BookEditorDraft(value))
    }

    private var needsCatalogDetails: Bool {
        draft.needsTitle || draft.needsAuthor || draft.cover == nil
    }

    var body: some View {
        @Bindable var fields = draft
        let code = draft.code
        let exactMatch = index.hasISBN(code, excluding: draft.id, profileID: draft.profileID)
        let blocked = loadingPhoto || fetchingDetails || (exactMatch && original?.isbn != code) || draft.needsTitle
        Form {
            if let original, original.shelf == .wishlist, draft.shelf == .owned {
                Text("Saving moves this wish to Owned and keeps its history.").font(.callout)
            }
            Section {
                Picker("Shelf", selection: $fields.shelf) {
                    ForEach(BookShelf.allCases, id: \.self) { Text($0.label).tag($0) }
                }.pickerStyle(.segmented)
            }
            Section {
                field("Title", prompt: "Required", text: \.title)
                    .focused($titleFocused)
                    .autocorrectionDisabled()
                field("Author", text: \.author).autocorrectionDisabled()
                field("ISBN", prompt: "ISBN-10 or ISBN-13", text: \.isbn).keyboardType(.asciiCapable).autocorrectionDisabled()
                if draft.canScan {
                    Button { scanningISBN = true } label: {
                        BookActionLabel(title: "Scan ISBN", icon: "barcode.viewfinder", tint: .teal)
                    }
                }
            } header: { AppSectionHeader(title: "Book information") }
            if code != nil && !exactMatch && code != resolvedISBN && (needsCatalogDetails || fetchingDetails) {
                Section {
                    if fetchingDetails {
                        ProgressView("Looking up ISBN…")
                    } else {
                        Button { lookupISBN = code } label: {
                            BookActionLabel(title: "Look up missing details", icon: "magnifyingglass", tint: .blue)
                        }.disabled(loadingPhoto)
                    }
                    if let lookupMessage { Text(lookupMessage).font(.footnote) }
                } footer: {
                    Text("Sends this ISBN to Open Library. Existing details and covers are kept.")
                }
            }
            BookEditorMatches(index: index, draft: draft, original: original, busy: loadingPhoto || fetchingDetails) { current, linked in
                original = current
                self.draft = BookEditorDraft(linked)
            } onConflict: {
                error = BookError.changed.errorDescription
            }
            Section {
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                    : AnyLayout(HStackLayout(spacing: 14))
                layout {
                    BookEditorCover(draft: draft)
                    coverActions.frame(maxWidth: .infinity, alignment: .leading)
                    BookFavoriteButton(favorite: draft.favorite) { draft.favorite.toggle() }
                }.padding(.vertical, 5)
            }
            Section {
                field("Series", text: \.series)
                formatPicker
                field("Language", text: \.language)
                if draft.shelf == .owned {
                    BookEditorRow(label: "Copies") { BookCopyCount(count: $fields.quantity) }
                    field("Location", prompt: "Room or shelf", text: \.location)
                }
                field("Notes", text: \.notes)
            } header: {
                AppSectionHeader(title: "Details")
            } footer: {
                Text("If this profile is shared, family members with access can see these details, including notes.")
            }
        }
        .bookListStyle()
        .onAppear {
            guard focusOnOpen else { return }
            focusOnOpen = false
            if !UIAccessibility.isVoiceOverRunning { titleFocused = true }
        }
        .navigationTitle(original == nil ? "Add book" : "Edit book")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if original == nil && !index.matches(draft.record, isbn: draft.code).isEmpty { confirmEdition = true }
                    else { save() }
                }.disabled(blocked)
            }
        }
        .confirmationDialog("A similar title is already saved. Add a separate entry?",
                            isPresented: $confirmEdition, titleVisibility: .visible) {
            Button("Add separate book", action: save)
            Button("Review matches", role: .cancel) {}
        }
        .appActionSheet(isPresented: $showingFormats, title: "Book format",
                        systemImage: "book.closed.fill", options: formatOptions)
        .sheet(isPresented: $scanningISBN) {
            NavigationStack {
                BookScanView(profileID: draft.profileID, shelf: draft.shelf, batch: false) { isbn, fetch in
                    draft.isbn = isbn
                    lookupISBN = fetch && needsCatalogDetails ? isbn : nil
                }
            }
        }
        .onChange(of: code) {
            lookupMessage = nil
            if code != lookupISBN { lookupISBN = nil }
            if code != resolvedISBN { resolvedISBN = nil }
        }
        .task(id: lookupISBN) {
            guard let code = lookupISBN else { return }
            defer { if !Task.isCancelled { lookupISBN = nil } }
            lookupMessage = nil
            guard !exactMatch else { return }
            do {
                let hits = try await BookCatalog.shared.editions([code])
                guard !Task.isCancelled, BookISBN.normalized(draft.isbn) == code else { return }
                guard let hit = hits.first else {
                    lookupMessage = "No matching edition. You can enter the details manually."
                    return
                }
                let edition = await hit.draft(profileID: draft.profileID, shelf: draft.shelf)
                guard !Task.isCancelled, BookISBN.normalized(draft.isbn) == code else { return }
                var value = draft.record
                value.fillDetails(from: edition)
                self.draft = BookEditorDraft(value)
                resolvedISBN = code
            } catch {
                if !Task.isCancelled { lookupMessage = "Lookup unavailable. Try again later or enter details manually." }
            }
        }
        .task(id: photo) {
            guard let photo else { return }
            loadingPhoto = true
            defer { loadingPhoto = false }
            guard let data = try? await photo.loadTransferable(type: Data.self),
                  let image = await BookCatalog.shared.coverData(data) else {
                if !Task.isCancelled { error = "Choose another cover image." }
                return
            }
            if !Task.isCancelled { draft.cover = image }
        }
        .bookError($error)
    }

    private var coverActions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Book cover").font(.headline)
            if loadingPhoto {
                ProgressView("Loading cover…")
            } else if draft.cover == nil {
                PhotosPicker(selection: $photo, matching: .images) {
                    HStack(spacing: 6) {
                        Image(systemName: "photo").accessibilityHidden(true)
                        Text("Choose cover")
                    }.font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(AppTheme.accent)
            } else {
                HStack(spacing: 12) {
                    PhotosPicker(selection: $photo, matching: .images) {
                        PhotoActionIcon(systemImage: "photo", tint: AppTheme.accent, size: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Change cover")
                    Button(role: .destructive) {
                        photo = nil
                        draft.cover = nil
                    } label: {
                        PhotoActionIcon(systemImage: "trash", tint: .red, size: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove cover")
                }
            }
        }
    }

    private var usesCustomFormat: Bool {
        customFormat || (!draft.format.isEmpty && !Self.formats.contains { $0.title == draft.format })
    }

    private var formatOptions: [AppActionSheetOption] {
        var options = Self.formats.map { format in
            AppActionSheetOption(id: format.title, title: format.title, systemImage: format.icon,
                                 tint: format.tint, isSelected: !usesCustomFormat && draft.format == format.title) {
                customFormat = false
                draft.format = format.title
            }
        }
        options.append(.init(id: "other", title: "Other", systemImage: "square.and.pencil",
                             tint: .orange, isSelected: usesCustomFormat) {
            if !usesCustomFormat { draft.format = "" }
            customFormat = true
        })
        options.append(.init(id: "none", title: "Not specified", systemImage: "minus.circle",
                             tint: .secondary, isSelected: !usesCustomFormat && draft.format.isEmpty) {
            customFormat = false
            draft.format = ""
        })
        return options
    }

    @ViewBuilder private var formatPicker: some View {
        let value = usesCustomFormat ? "Other" : (draft.format.isEmpty ? "Not specified" : draft.format)
        Button { showingFormats = true } label: {
            BookEditorRow(label: "Format") {
                HStack {
                    Text(value).foregroundStyle(AppTheme.accent)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Format")
        .accessibilityValue(value)
        if usesCustomFormat {
            field("Other", prompt: "Book format", text: \.format)
        }
    }

    private func field(_ label: String, prompt: String = "Optional",
                       text: ReferenceWritableKeyPath<BookEditorDraft, String>) -> some View {
        BookEditorField(label: label, prompt: prompt, draft: draft, field: text)
    }

    private func save() {
        var value = draft.record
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

private struct BookEditorMatches: View {
    let index: BookEditorIndex
    let draft: BookEditorDraft
    let original: BookRecord?
    let busy: Bool
    let link: (BookRecord, BookRecord) -> Void
    let onConflict: () -> Void

    var body: some View {
        let code = draft.code
        let candidates = index.matches(titleKey: BookRecord.titleKey(for: draft.title), isbn: code,
                                       excluding: draft.id, profileID: draft.profileID)
        let matches = candidates.compactMap(\.summary)
        let exactMatch = matches.contains { $0.isbn == code }
        if !matches.isEmpty {
            Section("Already on a shelf") {
                if exactMatch && original?.isbn != code {
                    Text("This ISBN is already saved. Open the matching book or change the ISBN.")
                        .font(.callout).foregroundStyle(.secondary)
                }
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
                    if original == nil, match.linking(draft.record) != nil {
                        Button(match.shelf == .wishlist && draft.shelf == .owned
                               ? "Use this wish and mark owned" : "Update this saved book") {
                            guard let current = candidates.first(where: { $0.id == match.id })?.record,
                                  let linked = current.linking(draft.record) else {
                                onConflict()
                                return
                            }
                            link(current, linked)
                        }.disabled(busy)
                    }
                }
                Text("For another copy of the same edition, open the saved book and adjust its quantity.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

private struct BookEditorField: View {
    let label: String
    let prompt: String
    @Bindable var draft: BookEditorDraft
    let field: ReferenceWritableKeyPath<BookEditorDraft, String>

    var body: some View {
        // A multiline field reports a different baseline for its placeholder.
        BookEditorRow(label: label, alignment: draft[keyPath: field].isEmpty ? .center : .firstTextBaseline) {
            TextField(label, text: $draft[dynamicMember: field], prompt: Text(prompt), axis: .vertical)
                .accessibilityLabel(label)
        }
    }
}

private struct BookEditorRow<Content: View>: View {
    let label: String
    var alignment: VerticalAlignment = .center
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var labelWidth: CGFloat = 82

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: 12))
        layout {
            Text(label).fontWeight(.medium)
                .frame(width: stacked ? nil : labelWidth, alignment: .leading)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline)
        .padding(.vertical, 4)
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
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Title, author, or ISBN", text: $text).submitLabel(.search).onSubmit(search)
                        .disabled(loading)
                        .onChange(of: text) { results = []; message = nil }
                }
                Button(action: search) {
                    BookActionLabel(title: "Search online", subtitle: "Open Library", icon: "globe", tint: .blue)
                }.disabled(loading || text.isEmpty)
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
                    BookActionLabel(title: result.title, subtitle: result.author, icon: "book.closed.fill")
                }.disabled(loading)
            }
            Button {
                let isbn = BookISBN.normalized(text)
                draft = BookRecord(profileID: profileID, title: isbn == nil ? text : "", isbn: isbn ?? "", shelf: shelf)
            } label: {
                BookActionLabel(title: "Enter manually", subtitle: "Add without an online lookup", icon: "square.and.pencil", tint: .orange)
            }.disabled(loading)
        }
        .bookListStyle()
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
        let selected = wishes.filter { selection.contains($0.id) }
        let preview = selected.map(\.wishlistLine).joined(separator: "\n\n")
        List {
            Section {
                Button(selected.count == wishes.count ? "Deselect all" : "Select all") {
                    selection = selected.count == wishes.count ? [] : Set(wishes.map(\.id))
                }.disabled(wishes.isEmpty)
                ForEach(wishes) { book in
                    Button {
                        if !selection.insert(book.id).inserted { selection.remove(book.id) }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: selection.contains(book.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selection.contains(book.id) ? AppTheme.accent : Color.secondary)
                            BookTile(book: entries.first(where: { $0.id == book.id })?.record ?? book)
                        }
                    }.buttonStyle(.plain).accessibilityAddTraits(selection.contains(book.id) ? .isSelected : [])
                }
            } header: {
                AppSectionHeader(title: "Choose books", subtitle: "\(selected.count) selected")
            } footer: {
                Text("This sends a static list. Recipients get no profile access or future updates.")
            }
            if !preview.isEmpty {
                Section { Text(preview).font(.subheadline) } header: { AppSectionHeader(title: "Preview") }
            }
        }
        .bookListStyle()
        .safeAreaInset(edge: .bottom) {
            if !preview.isEmpty {
                ShareLink(item: preview) {
                    Label("Share list (\(selected.count))", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).tint(AppTheme.accent).controlSize(.large).padding().background(.bar)
            }
        }
        .navigationTitle("Share wishlist")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
    }
}

/// Story Time stores the title at the time of reading, so later edits or
/// removals from a shelf never rewrite the child's history.
struct StoryTimeBookPicker: View {
    @Binding var title: String
    @State private var presented = false
    @State private var query = ""
    @Query private var owned: [BookEntry]

    init(profileID: UUID, title: Binding<String>) {
        _title = title
        _owned = Query(BookService.storyTimeBooks(profileID: profileID))
    }

    var body: some View {
        if !owned.isEmpty {
            Button {
                query = ""
                presented = true
            } label: {
                BookActionLabel(title: "Choose from library", icon: "books.vertical.fill")
            }
            .sheet(isPresented: $presented) {
                NavigationStack {
                    let matches = owned.filter { $0.summary?.matches(query) == true }
                    List(matches) { entry in
                        if let book = entry.record {
                            Button {
                                title = book.title
                                presented = false
                            } label: {
                                BookTile(book: book)
                            }.buttonStyle(.plain)
                        }
                    }
                    .bookListStyle()
                    .overlay { if matches.isEmpty { ContentUnavailableView.search(text: query) } }
                    .searchable(text: $query, prompt: "Title, author, or ISBN")
                    .navigationTitle("Choose a book")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { presented = false } }
                    }
                }
            }
        }
    }
}
