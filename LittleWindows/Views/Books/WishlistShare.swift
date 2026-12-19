import CoreTransferable
import PDFKit
import SwiftData
import SwiftUI

// This is the entire export surface. Keep shelf data, profile identity and
// personal notes out of both formats, and only load covers for the PDF.
struct WishlistDocument: Equatable {
    struct Item: Equatable {
        let title: String
        let byline: String
        let edition: String
        let isbn: String
        let cover: Data?

        init(_ book: BookRecord, cover: Data? = nil) {
            func clean(_ field: String) -> String {
                field.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            }
            title = clean(book.title)
            let author = clean(book.author)
            byline = author.isEmpty ? "" : "by \(author)"
            edition = [book.format, book.language].map(clean).filter { !$0.isEmpty }.joined(separator: " · ")
            isbn = book.isbn.isEmpty ? "" : "ISBN \(book.isbn)"
            self.cover = cover
        }
    }

    let items: [Item]
    static let title = "Book Wishlist"

    var message: String {
        guard !items.isEmpty else { return "" }
        let heading = "📚 \(Self.title) · \(BookLibraryText.count(items.count))"
        let books = items.enumerated().map { index, item in
            ["\(index + 1). \(item.title)", item.byline, item.edition, item.isbn]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        return ([heading] + books).joined(separator: "\n\n")
    }
}

struct WishlistShare: View {
    @Environment(\.dismiss) private var dismiss
    @Query private var entries: [BookEntry]
    @State private var selection = Set<UUID>()
    @State private var withCovers = false
    @State private var previewing = false

    init(profileID: UUID) {
        let shelf = BookShelf.wishlist.rawValue
        _entries = Query(filter: #Predicate<BookEntry> { $0.profileID == profileID && $0.shelfRaw == shelf }, sort: \.title)
    }

    var body: some View {
        let chosen = entries.filter { selection.contains($0.id) }
        let all = chosen.count == entries.count
        List {
            Section {
                ForEach(entries) { entry in
                    if let book = entry.summary {
                        row(book, source: entry)
                    }
                }
            } header: {
                HStack {
                    AppSectionHeader(title: "\(chosen.count) of \(entries.count) selected")
                    Spacer()
                    Button(all ? "Deselect all" : "Select all") {
                        selection = all ? [] : Set(entries.map(\.id))
                    }
                    .font(.subheadline.weight(.medium)).textCase(nil)
                }
            } footer: {
                Label("Only the selected books are shared. Your profile, notes and future changes stay private.",
                      systemImage: "lock.fill")
            }
        }
        .bookListStyle()
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView("No wishes to share", systemImage: "books.vertical")
            }
        }
        .navigationTitle("Share wishlist")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        .safeAreaInset(edge: .bottom) {
            if !entries.isEmpty {
                VStack(spacing: 12) {
                    Picker("Share as", selection: $withCovers) {
                        Text("Message").tag(false)
                        Text("PDF with covers").tag(true)
                    }.pickerStyle(.segmented)
                    if withCovers {
                        Button { previewing = true } label: {
                            Label("Preview PDF", systemImage: "doc.richtext").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        HStack {
                            Button("Preview") { previewing = true }.buttonStyle(.bordered)
                            WishlistMessageLink(message: document(chosen).message)
                        }
                    }
                }
                .disabled(chosen.isEmpty)
                .controlSize(.large).padding().background(.bar)
            }
        }
        .navigationDestination(isPresented: $previewing) {
            WishlistPreview(document: document(chosen), withCovers: withCovers)
        }
    }

    private func document(_ chosen: [BookEntry]) -> WishlistDocument {
        WishlistDocument(items: chosen.compactMap { entry in
            guard let book = entry.summary else { return nil }
            return WishlistDocument.Item(book, cover: withCovers ? entry.cover : nil)
        })
    }

    private func row(_ book: BookRecord, source: BookEntry) -> some View {
        let selected = selection.contains(book.id)
        return Button {
            if !selection.insert(book.id).inserted { selection.remove(book.id) }
        } label: {
            HStack(spacing: 14) {
                BookCover(book: book, source: source).equatable().frame(width: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title).font(.headline)
                    if !book.author.isEmpty { Text(book.author).font(.subheadline).foregroundStyle(.secondary) }
                    let edition = [book.format, book.language].filter { !$0.isEmpty }.joined(separator: " · ")
                    if !edition.isEmpty { Text(edition).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title2).foregroundStyle(selected ? AppTheme.accent : Color.secondary.opacity(0.55))
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct WishlistMessageLink: View {
    let message: String

    var body: some View {
        ShareLink(item: message, subject: Text(WishlistDocument.title)) {
            Label("Share message", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
        }.buttonStyle(.borderedProminent)
    }
}

private struct WishlistPreview: View {
    let document: WishlistDocument
    let withCovers: Bool
    @State private var pdf: WishlistPDF?

    var body: some View {
        Group {
            if document.items.isEmpty {
                ContentUnavailableView("No wishes to share", systemImage: "books.vertical")
            } else if withCovers {
                if let pdf {
                    WishlistPDFView(data: pdf.data)
                } else {
                    ProgressView("Preparing wishlist…")
                }
            } else {
                ScrollView {
                    Text(document.message)
                        .textSelection(.enabled).lineSpacing(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(20).appSurface().padding()
                }
            }
        }
        .background(AppTheme.background)
        .navigationTitle(withCovers ? "PDF preview" : "Message preview")
        .task(id: document) {
            pdf = nil
            guard withCovers, !document.items.isEmpty else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            pdf = document.renderPDF()
        }
        .safeAreaInset(edge: .bottom) {
            if !document.items.isEmpty {
                Group {
                    if !withCovers {
                        WishlistMessageLink(message: document.message)
                    } else if let pdf {
                        ShareLink(item: pdf, preview: SharePreview(WishlistDocument.title)) {
                            Label("Share PDF", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent)
                    }
                }
                .controlSize(.large).padding().background(.bar)
            }
        }
    }
}

struct WishlistPDF: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .pdf) { file in file.data }
            .suggestedFileName("Book-Wishlist.pdf")
    }
}

private struct WishlistPDFView: UIViewRepresentable {
    let data: Data

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = PDFDocument(data: data)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {}
}

extension WishlistDocument {
    @MainActor
    func renderPDF() -> WishlistPDF {
        let data = UIGraphicsPDFRenderer(bounds: ReportPDFLayout.pageBounds).pdfData { context in
            let layout = ReportPDFLayout(context: context, title: Self.title)
            layout.beginPage()
            layout.brandHeader(subtitle: BookLibraryText.count(items.count))
            for (index, item) in items.enumerated() {
                autoreleasepool { layout.book(item, number: index + 1) }
            }
            layout.footer()
        }
        return WishlistPDF(data: data)
    }
}

private extension ReportPDFLayout {
    func book(_ item: WishlistDocument.Item, number: Int) {
        let text = attributed(item.title, size: 17, bold: true)
        if !item.byline.isEmpty { text.append(attributed("\n\(item.byline)", size: 13)) }
        if !item.edition.isEmpty { text.append(attributed("\n\(item.edition)", size: 11, bold: true, color: Theme.accent)) }
        if !item.isbn.isEmpty { text.append(attributed("\n\(item.isbn)", size: 11, muted: true)) }
        let textWidth = width - 150
        let height = measured(text, width: textWidth)
        if height > 500 {
            flow(text, inset: 12, fill: Theme.surface)
            return
        }
        let rowHeight = max(104, height + 20)
        ensureRoom(rowHeight)
        let rect = CGRect(x: margin, y: y, width: width, height: rowHeight)
        card(rect, fill: Theme.surface)
        let cover = CGRect(x: rect.minX + 14, y: rect.midY - 40, width: 60, height: 80)
        if let data = item.cover, let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 {
            let scale = min(cover.width / image.size.width, cover.height / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let frame = CGRect(x: cover.midX - size.width / 2, y: cover.midY - size.height / 2,
                               width: size.width, height: size.height)
            context.cgContext.saveGState()
            UIBezierPath(roundedRect: frame, cornerRadius: 4).addClip()
            image.draw(in: frame)
            context.cgContext.restoreGState()
        } else {
            card(cover, fill: Theme.lavender, radius: 5)
            let symbol = UIImage(systemName: "book.closed.fill")?.withTintColor(Theme.accent, renderingMode: .alwaysOriginal)
            symbol?.draw(in: cover.insetBy(dx: 18, dy: 25))
        }
        text.draw(in: CGRect(x: cover.maxX + 16, y: rect.midY - height / 2, width: textWidth, height: height + 2))
        fixed(String(format: "%02d", number), rect: CGRect(x: rect.maxX - 56, y: rect.midY - 9, width: 40, height: 20),
              font: font(13, bold: true), color: Theme.accent, alignment: .right)
        space(rowHeight + 10)
    }
}
