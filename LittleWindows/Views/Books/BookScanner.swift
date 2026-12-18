import AVFoundation
import SwiftData
import SwiftUI
import VisionKit

struct BookScanView: View {
    let profileID: UUID
    let shelf: BookShelf
    let batch: Bool
    private let selectISBN: ((String) -> Void)?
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
    @State private var camera = false
    @State private var cameraFailed = false
    @State private var lookingUp = false
    @State private var error: String?
    @State private var restored = false
    @State private var review = false
    @State private var visible = true
    @State private var notice: String?

    init(profileID: UUID, shelf: BookShelf, batch: Bool, selectISBN: ((String) -> Void)? = nil) {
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
                    if !unknown.isEmpty {
                        Button {
                            failed.removeAll()
                            lookingUp = true
                        } label: {
                            if lookingUp { ProgressView("Looking up books…") }
                            else {
                                BookActionLabel(title: "Look up \(unknown.count) online", subtitle: "Open Library", icon: "globe", tint: .blue)
                            }
                        }.disabled(lookingUp)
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
                            codes.removeAll(); results.removeAll(); notice = nil
                        }.disabled(lookingUp)
                    }
                } footer: {
                    if !unknown.isEmpty {
                        Text("Only online lookups send ISBNs to Open Library. Check the suggested editions before saving.")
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
                    AppSectionHeader(title: batch ? "Scanned books" : "On this profile", subtitle: batch ? "\(codes.count)" : nil)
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
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .task { await restore() }
        .confirmationDialog("Clear all pending scans?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear stack", role: .destructive) {
                codes.removeAll()
                results.removeAll()
                restored = true
                persist()
                failed.removeAll()
                notice = nil
                review = false
            }
        }
        .task(id: lookingUp) { await lookup(unknown) }
        .sheet(item: $draft) { book in
            NavigationStack { BookEditor(value: book) {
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
            if !codes.isEmpty { notice = "Resumed \(codes.count) pending scans." }
        } catch {
            cacheWarning = true
            self.error = "The saved stack could not be read. Close to try again later or discard pending scans."
        }
    }

    private func lookup(_ unknown: [String]) async {
        guard lookingUp else { return }
        defer { lookingUp = false }
        notice = nil
        for offset in stride(from: 0, to: unknown.count, by: 20) {
            guard !Task.isCancelled else { return }
            let group = unknown.dropFirst(offset).prefix(20).filter { codes.contains($0) }
            guard !group.isEmpty else { continue }
            do {
                let hits = try await BookCatalog.shared.editions(group)
                failed.formUnion(Set(group).subtracting(hits.map(\.isbn)))
                for hit in hits {
                    guard !Task.isCancelled else { return }
                    let book = await hit.draft(profileID: profileID, shelf: shelf)
                    if codes.contains(hit.isbn) && !Task.isCancelled {
                        results[hit.isbn] = book
                        if batch {
                            do { try store.resolve(book) }
                            catch { cacheWarning = true }
                        }
                    }
                }
            } catch {
                if !Task.isCancelled {
                    notice = "Lookup interrupted. Retry the remaining ISBNs or enter their details by hand."
                }
                return
            }
        }
    }

    @ViewBuilder private var capture: some View {
        Section {
            if camera && !cameraFailed && phase == .active && visible && draft == nil {
                BookCamera(onCode: { captureCode($0) }, unavailable: { cameraFailed = true })
                    .frame(height: 190).listRowInsets(EdgeInsets())
            } else if cameraFailed {
                Text("Camera unavailable. Enter the printed ISBN below or check camera access in Settings.")
            } else {
                Button {
                    Task {
                        guard DataScannerViewController.isSupported,
                              await AVCaptureDevice.requestAccess(for: .video),
                              DataScannerViewController.isAvailable else {
                            cameraFailed = true
                            return
                        }
                        camera = true
                    }
                } label: {
                    BookActionLabel(title: "Start camera", subtitle: "Scan the barcode on the back cover", icon: "barcode.viewfinder", tint: .teal)
                }
            }
            HStack {
                TextField("Enter ISBN-10 or ISBN-13", text: $typed)
                    .keyboardType(.asciiCapable).autocorrectionDisabled().onSubmit { captureCode(typed) }
                Button(batch ? "Queue" : (selectISBN == nil ? "Check" : "Use")) { captureCode(typed) }.buttonStyle(.bordered).disabled(typed.isEmpty)
            }
        } footer: {
            if selectISBN != nil {
                Text("This fills in the ISBN. Review the book before saving. Online lookup is optional.")
            } else {
                Text(batch ? "Scan one barcode at a time. Swipe a queued book to remove it." : "Scanning checks both shelves without adding a book.")
            }
        }
    }

    @ViewBuilder private func resultRow(_ code: String, reviewData: BookScanReview) -> some View {
        if let matches = reviewData.byISBN[code] {
            ForEach(matches) { match in
                NavigationLink {
                    BookDetails(bookID: match.id, profileID: profileID)
                } label: {
                    VStack(alignment: .leading) {
                        Label(match.shelf == .wishlist ? "On wishlist" : "Already owned",
                              systemImage: match.shelf == .wishlist ? "bookmark.fill" : "checkmark.circle.fill")
                            .font(.caption.bold()).foregroundStyle(match.shelf == .wishlist ? Color.indigo : .green)
                        BookTile(book: entries.first(where: { $0.id == match.id })?.record ?? match)
                    }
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
                Text(failed.contains(code) ? "No catalog details available" : "No saved ISBN match").foregroundStyle(.secondary)
                Button("Enter details manually") {
                    draft = BookRecord(profileID: profileID, isbn: code, shelf: shelf)
                }.buttonStyle(.borderless)
            }
        }
    }

    private func captureCode(_ input: String) {
        guard let code = BookISBN.normalized(input) else {
            error = "Enter a valid ISBN-10 or ISBN-13."
            return
        }
        typed = ""
        if let selectISBN {
            guard visible else { return }
            visible = false
            camera = false
            selectISBN(code)
            dismiss()
            return
        }
        guard !codes.contains(code), batch || codes.isEmpty else {
            notice = "This ISBN is already in the queue."
            return
        }
        codes.append(code)
        persist()
        failed.remove(code)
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
