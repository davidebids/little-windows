import AVFoundation
import SwiftData
import SwiftUI
import VisionKit

struct BookScanView: View {
    let profileID: UUID
    let shelf: BookShelf
    let batch: Bool
    private let selectISBN: ((String, Bool) -> Void)?
    @Query private var entries: [BookEntry]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    private let store: BookScanStore
    @State private var cacheWarning = false
    @State private var restoring = false
    @State private var codes: [String] = []
    @State private var results: [String: BookRecord] = [:]
    @State private var confirmClear = false
    @State private var receiving: [BookRecord] = []
    @State private var failed = Set<String>()
    @State private var typed = ""
    @State private var draft: BookRecord?
    @State private var cameraFailed = false
    @AppStorage("books.automaticISBNLookup") private var automaticLookup = true
    @State private var pending = Set<String>()
    @State private var interrupted = Set<String>()
    private var lookingUp: Bool { !pending.isEmpty }
    @State private var error: String?
    @State private var restored = false
    @State private var review = false
    @State private var visible = true
    @State private var notice: String?

    init(profileID: UUID, shelf: BookShelf, batch: Bool, selectISBN: ((String, Bool) -> Void)? = nil) {
        self.profileID = profileID
        self.shelf = shelf
        self.batch = batch && selectISBN == nil
        self.selectISBN = selectISBN
        _entries = Query(filter: #Predicate<BookEntry> { $0.profileID == profileID })
        store = BookScanStore(profileID: profileID, shelf: shelf)
    }

    private var stack: BookScanReview {
        BookScanReview(stored: entries.compactMap(\.summary), candidates: codes.compactMap { results[$0] })
    }

    var body: some View {
        let reviewData = stack
        let known = reviewData.byISBN
        let ready = reviewData.ready
        let wishes = batch && shelf == .owned ? reviewData.matchedWishes(for: codes) : []
        let included = receiving == wishes ? receiving : []
        let total = ready.count + included.count
        let unknown = codes.filter { known[$0] == nil && results[$0] == nil }
        let remainingLookups = unknown.filter { !pending.contains($0) }
        // Appending a scan must not cancel the request already in flight.
        let group = Array(codes.lazy.filter { pending.contains($0) }.prefix(20))
        List {
            if cacheWarning {
                Section {
                    Text("This stack couldn’t be saved on this device. Finish reviewing before closing.")
                    if restored { Button("Retry saving stack", action: persist).disabled(lookingUp) }
                    Button("Discard pending scans", role: .destructive) { confirmClear = true }
                }
            }
            if restoring { ProgressView("Restoring stack…") }
            if !restoring && (!batch || restored) && (!review || codes.isEmpty) && (batch || codes.isEmpty) {
                capture
            }
            if let notice, !review {
                Label(notice, systemImage: "info.circle").font(.subheadline).foregroundStyle(.secondary)
            }
            if !codes.isEmpty {
                if batch && review {
                    let existing = codes.filter { known[$0] != nil }.count
                    let remaining = codes.count - ready.count - existing
                    VStack(alignment: .leading, spacing: 14) {
                        AppSectionHeader(title: "Review stack", subtitle: shelf.label)
                        HStack(alignment: .top, spacing: 8) {
                            count(total, "Ready", "checkmark.circle.fill", .green)
                            count(existing - included.count, "On shelf", "books.vertical.fill", .indigo)
                            count(remaining, "To check", "exclamationmark.circle.fill", .orange)
                        }
                        if let notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
                    }.bookCardRow()
                }
                Section {
                    if !remainingLookups.isEmpty {
                        let retry = remainingLookups.contains { failed.contains($0) || interrupted.contains($0) }
                        Button {
                            pending.formUnion(remainingLookups)
                        } label: {
                            BookActionLabel(title: retry ? "Retry lookup" : "Look up \(remainingLookups.count) online",
                                            subtitle: "Open Library", icon: "globe", tint: .blue)
                        }
                    }
                    if batch {
                        Button {
                            review.toggle()
                        } label: {
                            BookActionLabel(title: review ? "Resume scanning" : "Review stack (\(codes.count))",
                                            icon: review ? "barcode.viewfinder" : "square.stack.fill", tint: .teal)
                        }
                        let owned = codes.filter { code in
                            guard let matches = known[code], matches.count == 1 else { return false }
                            return matches.first?.shelf == .owned
                        }
                        if review && !wishes.isEmpty {
                            Toggle(isOn: Binding(
                                get: { !included.isEmpty },
                                set: { receiving = $0 ? wishes : [] }
                            )) {
                                BookActionLabel(title: "Move matching wishes to Owned",
                                                subtitle: wishes.count == 1 ? "1 exact ISBN match" : "\(wishes.count) exact ISBN matches",
                                                icon: "bookmark.fill")
                            }
                            .disabled(lookingUp)
                        }
                        if review && !owned.isEmpty {
                            Button { remove(Set(owned)) } label: {
                                BookActionLabel(title: "Skip already owned (\(owned.count))", icon: "forward.fill")
                            }.disabled(lookingUp)
                        }
                    } else {
                        Button("Check another book", systemImage: "barcode.viewfinder") {
                            remove(Set(codes))
                        }
                    }
                }
                Section {
                    ForEach(codes.reversed(), id: \.self) { code in
                        resultRow(code, reviewData: reviewData)
                            .swipeActions {
                                if batch {
                                    Button("Remove", role: .destructive) { remove([code]) }
                                }
                            }
                    }
                } header: {
                    let onShelf = codes.first.map { known[$0] != nil } ?? false
                    AppSectionHeader(title: batch ? "Scanned books" : (onShelf ? "On this profile" : "Book details"),
                                     subtitle: batch ? "\(codes.count)" : nil)
                }
            }
        }
        .bookListStyle()
        .navigationTitle(batch ? "Scan stack" : (selectISBN == nil ? "Check a book" : "Add ISBN"))
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            if batch && !codes.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear stack", systemImage: "trash", role: .destructive) { confirmClear = true }
                        .disabled(lookingUp)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if batch && review && total > 0 {
                Button {
                    save(ready, receiving: included)
                } label: {
                    Text("Save \(total) to \(shelf.label)").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(AppTheme.accent).controlSize(.large).disabled(lookingUp)
                .padding().background(.bar)
            }
        }
        .onChange(of: wishes) { receiving = [] }
        .onChange(of: review) { if !review { receiving = [] } }
        .onChange(of: phase) { if phase == .active { cameraFailed = false } }
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .task { await restore() }
        .confirmationDialog("Clear all pending scans?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear stack", role: .destructive) {
                restored = true
                remove(Set(codes))
            }
        }
        .onChange(of: automaticLookup) { if !automaticLookup { pending.removeAll() } }
        .task(id: group.first) { await lookup(group) }
        .sheet(item: $draft) { book in
            NavigationStack { BookEditor(value: book, fromCatalog: results[book.isbn] != nil) {
                remove([book.isbn])
                if !batch { dismiss() }
            } }
        }
        .bookError($error)
    }

    private func count(_ value: Int, _ label: String, _ symbol: String, _ tint: Color) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text("\(value)").font(.title2.bold().monospacedDigit())
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func restore() async {
        guard batch && !restored else { return }
        restoring = true
        defer { restoring = false }
        do {
            let pending = try store.codes()
            var loaded: [String: BookRecord] = [:]
            for code in pending {
                guard !Task.isCancelled else { return }
                loaded[code] = store.result(for: code)
                await Task.yield()
            }
            codes = pending
            results = loaded
            restored = true
            if !codes.isEmpty {
                notice = codes.count == 1 ? "Resumed 1 pending scan." : "Resumed \(codes.count) pending scans."
            }
        } catch {
            cacheWarning = true
            self.error = "The saved stack could not be read. Close to try again later or discard pending scans."
        }
    }

    private func lookup(_ group: [String]) async {
        guard !group.isEmpty, !Task.isCancelled else { return }
        let known = stack.byISBN
        let requested = group.filter { pending.contains($0) && known[$0] == nil && results[$0] == nil }
        defer {
            if !Task.isCancelled { pending.subtract(group) }
        }
        guard !requested.isEmpty else { return }
        failed.subtract(requested)
        interrupted.subtract(requested)
        do {
            let hits = try await BookCatalog.shared.editions(requested)
            guard !Task.isCancelled else { return }
            failed.formUnion(Set(requested).intersection(pending).subtracting(hits.map(\.isbn)))
            for hit in hits {
                guard !Task.isCancelled else { return }
                guard pending.contains(hit.isbn) else { continue }
                let book = await hit.draft(profileID: profileID, shelf: shelf)
                guard !Task.isCancelled, pending.contains(hit.isbn) else { continue }
                results[hit.isbn] = book
                if batch {
                    do { try store.resolve(book) }
                    catch { cacheWarning = true }
                }
            }
        } catch {
            if !Task.isCancelled { interrupted.formUnion(Set(requested).intersection(pending)) }
        }
    }

    @ViewBuilder private var capture: some View {
        Section {
            if cameraFailed {
                Text("Camera unavailable. Enter the printed ISBN below or check camera access in Settings.")
            } else if phase == .active && visible && draft == nil {
                BookCameraPreview(onCode: captureCode, unavailable: { cameraFailed = true })
                    .frame(height: 190).listRowInsets(EdgeInsets())
            }
            HStack {
                TextField("Enter ISBN-10 or ISBN-13", text: $typed)
                    .keyboardType(.asciiCapable).autocorrectionDisabled().onSubmit { captureCode(typed) }
                Button(batch ? "Queue" : (selectISBN == nil ? "Check" : "Use")) { captureCode(typed) }.buttonStyle(.bordered).disabled(typed.isEmpty)
            }
            Toggle("Look up new ISBNs automatically", isOn: $automaticLookup)
        } footer: {
            if automaticLookup {
                Text("New ISBNs go to Open Library for book details and covers. Owned and Wishlist are checked first. Review before saving.")
            } else {
                Text("Check Owned and Wishlist on this device. You can look up missing details separately.")
            }
        }
    }

    @ViewBuilder private func resultRow(_ code: String, reviewData: BookScanReview) -> some View {
        if let matches = reviewData.byISBN[code] {
            ForEach(matches) { match in
                NavigationLink {
                    BookDetails(bookID: match.id, profileID: profileID)
                } label: {
                    BookTile(book: entries.first(where: { $0.id == match.id })?.record ?? match,
                             showsShelfStatus: true)
                        .padding(.vertical, 4)
                }
            }
            if matches.count == 1, let wish = matches.first, wish.shelf == .wishlist, !receiving.contains(where: { $0.id == wish.id }) {
                Button("Mark owned · \(wish.title)", systemImage: "checkmark.circle") {
                    do {
                        try BookService.add([], profileID: profileID, context: context, receiving: [wish])
                        remove([code])
                        notice = "Moved \(wish.title) to Owned."
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderless)
            }
        } else if let book = results[code] {
            VStack(alignment: .leading, spacing: 8) {
                BookTile(book: book)
                Text(code).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                let similar = (reviewData.byTitle[book.titleKey] ?? []).filter { $0.id != book.id }
                ForEach(similar.filter { results[$0.isbn]?.id != $0.id }) { other in
                    NavigationLink {
                        BookDetails(bookID: other.id, profileID: profileID)
                    } label: {
                        Label("Possible other edition · \(other.shelf.label) \(other.format) \(other.language)", systemImage: "books.vertical").font(.footnote)
                    }
                }
                if batch && !similar.isEmpty {
                    Text("Similar title. Review and save this edition individually.").font(.footnote).foregroundStyle(.secondary)
                }
                Button(batch ? "Edit and save individually" : "Review and add") { draft = book }
                    .buttonStyle(.borderless)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(code).font(.body.monospacedDigit())
                if pending.contains(code) {
                    ProgressView("Looking up book…")
                } else {
                    Text(interrupted.contains(code) ? "Lookup unavailable. Retry or enter details manually."
                         : failed.contains(code) ? "No catalog details available" : "No saved ISBN match")
                        .foregroundStyle(.secondary)
                    Button("Enter details manually") {
                        draft = BookRecord(profileID: profileID, isbn: code, shelf: shelf)
                    }.buttonStyle(.borderless)
                }
            }
        }
    }

    private func captureCode(_ input: String) {
        guard visible, !review, draft == nil else { return }
        guard let code = BookISBN.normalized(input) else {
            error = "Enter a valid ISBN-10 or ISBN-13."
            return
        }
        typed = ""
        let fetch = automaticLookup && !entries.contains { $0.isbn == code }
        if let selectISBN {
            visible = false
            selectISBN(code, fetch)
            dismiss()
            return
        }
        guard !codes.contains(code), batch || codes.isEmpty else {
            notice = "This ISBN is already in the queue."
            return
        }
        codes.append(code)
        persist()
        if fetch { pending.insert(code) }
        notice = batch ? "Last scan · \(code)" : nil
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func persist() {
        guard batch else { return }
        do {
            try store.setCodes(codes)
            if cacheWarning {
                for book in results.values { try store.resolve(book) }
            }
            cacheWarning = false
        } catch { cacheWarning = true }
    }

    private func remove(_ removed: Set<String>) {
        codes.removeAll { removed.contains($0) }
        for code in removed { results[code] = nil }
        failed.subtract(removed)
        interrupted.subtract(removed)
        pending.subtract(removed)
        if codes.isEmpty { review = false }
        notice = nil
        persist()
    }

    private func save(_ books: [BookRecord], receiving wishes: [BookRecord]) {
        do {
            try BookService.add(books, profileID: profileID, context: context,
                                requireDistinctTitles: true, receiving: wishes)
            let saved = Set((books + wishes).map(\.isbn))
            remove(saved)
            notice = "Saved \(saved.count) to \(shelf.label)."
            if codes.isEmpty && !cacheWarning { dismiss() }
        } catch { self.error = error.localizedDescription }
    }
}

/// Camera access belongs to the visible capture surface. Returning from a
/// review, sheet or background session starts a fresh scanner.
private struct BookCameraPreview: View {
    let onCode: (String) -> Void
    let unavailable: () -> Void
    @State private var ready = false

    var body: some View {
        Group {
            if ready {
                BookCamera(onCode: onCode, unavailable: unavailable)
            } else {
                ProgressView("Opening camera…").frame(maxWidth: .infinity)
            }
        }
        .task {
            guard DataScannerViewController.isSupported else { unavailable(); return }
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled else { return }
            if allowed && DataScannerViewController.isAvailable {
                ready = true
            } else {
                unavailable()
            }
        }
    }
}

private struct BookCamera: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let unavailable: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.ean13])],
            qualityLevel: .balanced, recognizesMultipleItems: false, isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        do { try scanner.startScanning() }
        catch { Task { @MainActor in unavailable() } }
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.delegate = nil
        controller.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let camera: BookCamera
        init(_ camera: BookCamera) { self.camera = camera }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let barcode) in addedItems {
                if let value = barcode.payloadStringValue, BookISBN.normalized(value) != nil {
                    camera.onCode(value)
                    return
                }
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            camera.unavailable()
        }
    }
}
