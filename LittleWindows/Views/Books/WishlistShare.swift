import CoreTransferable
import PDFKit
import SwiftData
import SwiftUI

// Both formats include the display name. Only the PDF includes covers.
// Never pass the profile object or personal notes to a share provider.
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
    let profileName: String

    var heading: String {
        let name = profileName.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return name.isEmpty ? Self.title : "\(name)’s \(Self.title)"
    }

    static let title = "Book Wishlist"

    var message: String {
        guard !items.isEmpty else { return "" }
        let header = "📚 \(heading) · \(BookLibraryText.count(items.count))"
        let books = items.enumerated().map { index, item in
            ["\(index + 1). \(item.title)", item.byline, item.edition, item.isbn]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        return ([header] + books).joined(separator: "\n\n")
    }
}

struct WishlistShare: View {
    @Environment(\.dismiss) private var dismiss
    @Query private var entries: [BookEntry]
    @State private var selection = Set<UUID>()
    @State private var asPDF = false
    @State private var previewing = false

    private let profile: CareProfile

    init(profile: CareProfile) {
        self.profile = profile
        let profileID = profile.id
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
                Label("Shares the profile name and selected books. Notes and future changes stay private.",
                      systemImage: "lock.fill")
            }
        }
        .bookListStyle()
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView("No wishes to share", systemImage: "books.vertical")
            }
        }
        .navigationTitle("Share Wishlist")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        .safeAreaInset(edge: .bottom) {
            if !entries.isEmpty {
                VStack(spacing: 12) {
                    Picker("Share as", selection: $asPDF) {
                        Text("Message").tag(false)
                        Text("PDF").tag(true)
                    }.pickerStyle(.segmented)
                    Group {
                        if asPDF {
                            previewButton
                        } else {
                            let share = WishlistMessageLink(document: document(chosen))
                            ViewThatFits(in: .horizontal) {
                                HStack {
                                    previewButton.fixedSize(horizontal: true, vertical: false)
                                    share
                                }
                                VStack {
                                    previewButton
                                    share
                                }
                            }
                        }
                    }
                    .disabled(chosen.isEmpty)
                }
                .controlSize(.large).padding().background(.bar)
            }
        }
        .navigationDestination(isPresented: $previewing) {
            WishlistPreview(document: document(chosen), asPDF: asPDF)
        }
    }

    private var previewButton: some View {
        Button { previewing = true } label: {
            Label(asPDF ? "Preview PDF" : "Preview", systemImage: asPDF ? "doc.richtext" : "eye")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
    }

    private func document(_ chosen: [BookEntry]) -> WishlistDocument {
        WishlistDocument(items: chosen.compactMap { entry in
            guard let book = entry.summary else { return nil }
            return WishlistDocument.Item(book, cover: asPDF ? entry.cover : nil)
        }, profileName: profile.name)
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
    let document: WishlistDocument

    var body: some View {
        ShareLink(item: document.message, subject: Text(document.heading)) {
            Label("Share message", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
        }.buttonStyle(.borderedProminent)
    }
}

private struct WishlistPreview: View {
    let document: WishlistDocument
    let asPDF: Bool
    @State private var pdf: WishlistPDF?

    var body: some View {
        Group {
            if document.items.isEmpty {
                ContentUnavailableView("No wishes to share", systemImage: "books.vertical")
            } else if asPDF {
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
        .navigationTitle(asPDF ? "PDF preview" : "Message preview")
        .task(id: document) {
            pdf = nil
            guard asPDF, !document.items.isEmpty else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            pdf = document.renderPDF()
        }
        .safeAreaInset(edge: .bottom) {
            if !document.items.isEmpty {
                Group {
                    if !asPDF {
                        WishlistMessageLink(document: document)
                    } else if let pdf {
                        ShareLink(item: pdf, preview: SharePreview(document.heading)) {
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
            layout.wishlistHeader(heading, count: items.count)
            for (index, item) in items.enumerated() {
                autoreleasepool { layout.book(item, number: index + 1) }
            }
            layout.footer()
        }
        return WishlistPDF(data: data)
    }
}

private extension ReportPDFLayout {
    func wishlistHeader(_ heading: String, count: Int) {
        let titleWidth = width - 145
        let title = attributed(heading, size: 26, bold: true)
        let height = measured(title, width: titleWidth)
        if height > 420 {
            brandHeader(subtitle: BookLibraryText.count(count))
            flow(title)
            return
        }
        let rect = CGRect(x: margin, y: y, width: width, height: max(98, height + 61))
        card(rect, fill: Theme.lavender, radius: 18)
        let x = rect.minX + 20
        brandLogo(in: CGRect(x: x, y: rect.minY + 13, width: 20, height: 20))
        fixed("Little Windows", rect: CGRect(x: x + 26, y: rect.minY + 15, width: titleWidth, height: 18),
              font: font(12, bold: true), color: Theme.accent)
        title.draw(in: CGRect(x: x, y: rect.minY + 36, width: titleWidth, height: height + 3))
        let date = Date.now.formatted(date: .abbreviated, time: .omitted)
        fixed("\(BookLibraryText.count(count))  ·  \(date)",
              rect: CGRect(x: x, y: rect.maxY - 23, width: titleWidth, height: 17),
              font: font(11, bold: true), color: Theme.muted)

        let center = CGPoint(x: rect.maxX - 64, y: rect.midY)
        UIColor.white.withAlphaComponent(0.8).setFill()
        UIBezierPath(ovalIn: CGRect(x: center.x - 38, y: center.y - 38, width: 76, height: 76)).fill()
        space(rect.height + 12)
        drawBooks(at: center, scale: 1)
    }

    // Draw directly in PDF coordinates so the artwork also prints correctly
    // in readers that don't support symbol image masks.
    func drawBooks(at center: CGPoint, scale: CGFloat) {
        let cg = context.cgContext
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.translateBy(x: center.x, y: center.y)
        cg.scaleBy(x: scale, y: scale)
        let gold = UIColor(red: 0.95, green: 0.61, blue: 0.19, alpha: 1)
        let teal = UIColor(red: 0.15, green: 0.65, blue: 0.65, alpha: 1)
        func spine(_ x: CGFloat, _ height: CGFloat, _ color: UIColor, tilt: CGFloat = 0) {
            cg.saveGState()
            cg.translateBy(x: x, y: 21)
            cg.rotate(by: tilt)
            color.setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: -height, width: 12, height: height), cornerRadius: 2.5).fill()
            UIColor.white.withAlphaComponent(0.85).setFill()
            for y in [-height + 5, -height + 8, -7] {
                UIRectFill(CGRect(x: 2, y: y, width: 8, height: 1.5))
            }
            cg.restoreGState()
        }
        spine(-23, 37, Theme.accent)
        spine(-9, 44, teal)
        spine(15, 35, gold, tilt: -0.32)
        func star(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
            let path = UIBezierPath()
            path.move(to: CGPoint(x: x, y: y - radius))
            for point in [CGPoint(x: x + radius * 0.75, y: y), CGPoint(x: x, y: y + radius),
                          CGPoint(x: x - radius * 0.75, y: y), CGPoint(x: x, y: y - radius)] {
                path.addQuadCurve(to: point, controlPoint: CGPoint(x: x, y: y))
            }
            gold.setFill()
            path.fill()
        }
        star(29, -26, 11)
        star(39, -18, 5)
        star(-34, 13, 8)
    }

    func book(_ item: WishlistDocument.Item, number: Int) {
        let text = attributed(item.title, size: 19, bold: true)
        if !item.byline.isEmpty { text.append(attributed("\n\(item.byline)", size: 14, muted: true)) }
        let textWidth = width - 162
        let edition = attributed(item.edition, size: 12, bold: true, color: Theme.accent)
        let isbn = attributed(item.isbn, size: 11, muted: true)
        let tagWidth = ceil(edition.size().width) + 20
        let fits = tagWidth + isbn.size().width + 14 <= textWidth
        let hasMetadata = !item.edition.isEmpty || !item.isbn.isEmpty
        if !fits {
            if !item.edition.isEmpty { text.append(attributed("\n" + item.edition, size: 12, bold: true, color: Theme.accent)) }
            if !item.isbn.isEmpty { text.append(attributed("\n" + item.isbn, size: 11, muted: true)) }
        }
        let textHeight = measured(text, width: textWidth)
        let height = textHeight + (hasMetadata && fits ? 30 : 0)
        if height > 500 {
            if fits && hasMetadata {
                text.append(attributed("\n" + [item.edition, item.isbn].filter { !$0.isEmpty }.joined(separator: " · "), size: 12))
            }
            flow(text, inset: 12, fill: Theme.surface)
            return
        }
        let rowHeight = max(104, height + 16)
        ensureRoom(rowHeight)
        let rect = CGRect(x: margin, y: y, width: width, height: rowHeight)
        card(rect, fill: Theme.surface)
        let cover = CGRect(x: rect.minX + 14, y: rect.midY - 44, width: 68, height: 88)
        if let data = item.cover, let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 {
            let scale = min(cover.width / image.size.width, cover.height / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let frame = CGRect(x: cover.midX - size.width / 2, y: cover.midY - size.height / 2,
                               width: size.width, height: size.height)
            context.cgContext.saveGState()
            let path = UIBezierPath(roundedRect: frame, cornerRadius: 4)
            context.cgContext.setShadow(offset: CGSize(width: 1, height: 2), blur: 4, color: Theme.ink.withAlphaComponent(0.24).cgColor)
            UIColor.white.setFill()
            path.fill()
            context.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            path.addClip()
            image.draw(in: frame)
            Theme.ink.withAlphaComponent(0.15).setFill()
            UIRectFill(CGRect(x: frame.minX + 2, y: frame.minY, width: 2, height: frame.height))
            context.cgContext.restoreGState()
        } else {
            card(cover, fill: Theme.lavender, radius: 5)
            drawBooks(at: CGPoint(x: cover.midX, y: cover.midY), scale: 0.68)
        }
        let x = cover.maxX + 16
        let top = rect.midY - height / 2
        text.draw(in: CGRect(x: x, y: top, width: textWidth, height: textHeight + 2))
        if fits && hasMetadata {
            let tag = CGRect(x: x, y: top + textHeight + 7, width: tagWidth, height: 23)
            if !item.edition.isEmpty {
                card(tag, fill: Theme.lavender, radius: 11.5)
                edition.draw(at: CGPoint(x: x + 10, y: tag.minY + 4))
            }
            isbn.draw(at: CGPoint(x: item.edition.isEmpty ? x : tag.maxX + 12, y: tag.minY + 5))
        }
        let numberRect = CGRect(x: rect.maxX - 47, y: rect.midY - 15, width: 30, height: 30)
        card(numberRect, fill: .white, radius: 15)
        fixed(String(number), rect: numberRect.insetBy(dx: 0, dy: 6), font: font(13, bold: true),
              color: Theme.accent, alignment: .center)
        space(rowHeight + 10)
    }
}
