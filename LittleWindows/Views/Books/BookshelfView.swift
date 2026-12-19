import SwiftUI

struct BookshelfView: View {
    let books: [BookRecord]
    let sources: [UUID: BookEntry]
    let repeated: Set<String>
    @State private var width: CGFloat = 0
    @ScaledMetric(relativeTo: .subheadline) private var minimumSlot: CGFloat = 108

    var body: some View {
        let columns = max(1, Int(width / max(100, minimumSlot)))
        let rows = width > 0 ? (books.count + columns - 1) / columns : 0
        let slot = width / CGFloat(columns)
        let coverWidth = min(140, slot * 0.82)
        let coverHeight = coverWidth / 0.73
        LazyVStack(alignment: .leading, spacing: 21) {
            ForEach(0..<rows, id: \.self) { row in
                let start = row * columns
                HStack(alignment: .top, spacing: 0) {
                    ForEach(books[start..<min(start + columns, books.count)]) { book in
                        NavigationLink(value: CareNavigationRoute.book(profileID: book.profileID, bookID: book.id)) {
                            VStack(spacing: 20) {
                                BookCover(book: book, onShelf: true, source: sources[book.id])
                                    .equatable()
                                    .frame(width: coverWidth, height: coverHeight)
                                caption(book)
                            }
                            .frame(width: slot)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue([book.favorite ? "Favorite" : "", book.quantity > 1 ? "\(book.quantity) copies" : ""]
                            .filter { !$0.isEmpty }.joined(separator: ", "))
                    }
                    if start + columns > books.count {
                        Spacer(minLength: 0)
                        ShelfPlant()
                            .frame(width: coverWidth * 0.76, height: coverWidth * 0.92)
                            .frame(width: slot, height: coverHeight, alignment: .bottom)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .top) {
                    ShelfLedge().padding(.top, coverHeight - 5)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private func caption(_ book: BookRecord) -> some View {
        VStack(spacing: 3) {
            Text(book.title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            let detail = book.author.isEmpty ? book.format : book.author
            if !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if repeated.contains(book.isbn) {
                Label("Repeated ISBN", systemImage: "exclamationmark.triangle")
                    .font(.caption)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 3)
    }
}

private struct ShelfLedge: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let top = dark ? Color(red: 0.56, green: 0.39, blue: 0.29) : Color(red: 0.96, green: 0.84, blue: 0.70)
        let edge = dark ? Color(red: 0.37, green: 0.23, blue: 0.18) : Color(red: 0.80, green: 0.60, blue: 0.42)
        Canvas { context, size in
            let w = size.width
            let lip: CGFloat = 8
            var surface = Path()
            surface.addLines([CGPoint(x: 9, y: 0), CGPoint(x: w - 9, y: 0),
                              CGPoint(x: w, y: lip), CGPoint(x: 0, y: lip)])
            surface.closeSubpath()
            context.fill(surface, with: .linearGradient(Gradient(colors: [edge, top, top]),
                                                        startPoint: .zero, endPoint: CGPoint(x: 0, y: lip)))
            let front = Path(roundedRect: CGRect(x: 0, y: lip - 1, width: w, height: size.height - lip + 1), cornerRadius: 2)
            context.fill(front, with: .linearGradient(Gradient(colors: [top, edge, edge, edge.opacity(0.9)]),
                                                     startPoint: CGPoint(x: 0, y: lip - 1),
                                                     endPoint: CGPoint(x: 0, y: size.height)))
            context.clip(to: front)
            for i in 0..<4 {
                let y = lip + CGFloat(i) * 1.6
                var grain = Path()
                grain.move(to: CGPoint(x: 0, y: y))
                grain.addCurve(to: CGPoint(x: w, y: y + 0.5),
                               control1: CGPoint(x: w * 0.32, y: y - CGFloat(i)),
                               control2: CGPoint(x: w * 0.6, y: y + CGFloat(i)))
                context.stroke(grain, with: .color(i.isMultiple(of: 2) ? .white.opacity(0.3) : .black.opacity(0.09)),
                               lineWidth: 0.65)
            }
        }
        .frame(height: 14)
        .padding(.horizontal, -5)
        .shadow(color: .black.opacity(dark ? 0.5 : 0.17), radius: 4, y: 5)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct BookCover: View, Equatable {
    private let id: UUID
    private let title: String
    private let data: Data?
    private let onShelf: Bool
    private let favorite: Bool
    private let quantity: Int

    init(book: BookRecord, onShelf: Bool = false, source: BookEntry? = nil) {
        id = book.id
        title = book.title
        data = source?.cover ?? book.cover
        self.onShelf = onShelf
        favorite = onShelf && book.favorite
        quantity = onShelf ? book.quantity : 1
    }

    var body: some View {
        let image = data.flatMap { UIImage(data: $0) }
        let ratio = image.map { $0.size.width / max(1, $0.size.height) } ?? 0.73
        Color.clear.aspectRatio(0.73, contentMode: .fit)
            .overlay(alignment: onShelf ? .bottom : .center) {
                Color.clear.aspectRatio(ratio, contentMode: .fit)
                    .overlay {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFit()
                        } else {
                            clothCover
                        }
                    }
                    .overlay(alignment: .leading) {
                        LinearGradient(colors: [.black.opacity(0.24), .white.opacity(0.22), .clear,
                                                .black.opacity(0.19), .white.opacity(0.13), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: onShelf ? 13 : 8)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(.white.opacity(0.18), lineWidth: 0.7) }
                    .shadow(color: .black.opacity(0.25), radius: 1, x: 1, y: 1)
                    .shadow(color: .black.opacity(onShelf ? 0.24 : 0.12), radius: 4, x: 2, y: 3)
                    .overlay(alignment: .topTrailing) {
                        if onShelf && favorite { favoriteRibbon }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if onShelf && quantity > 1 {
                            Text("×\(quantity)").font(.caption2.bold()).foregroundStyle(.white)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(.black.opacity(0.68), in: Capsule()).padding(4)
                        }
                    }
            }
            .accessibilityHidden(true)
    }

    private var favoriteRibbon: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 24)
            .padding(.bottom, 6)
            .background(.pink.gradient)
            .mask {
                Canvas { context, size in
                    var flag = Path()
                    flag.addLines([.zero, CGPoint(x: size.width, y: 0), CGPoint(x: size.width, y: size.height),
                                   CGPoint(x: size.width / 2, y: size.height - 5), CGPoint(x: 0, y: size.height)])
                    context.fill(flag, with: .color(.white))
                }
            }
            .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
            .padding(.trailing, 6)
            .offset(y: -1)
    }

    private var clothCover: some View {
        let colors: [Color] = [.indigo, .teal, .brown, .purple, .pink, .blue]
        let color = colors[Int(id.uuid.0) % colors.count]
        return Rectangle().fill(color.gradient)
            .overlay(.black.opacity(0.18))
            .overlay {
                GeometryReader { geo in
                    let w = geo.size.width
                    VStack(spacing: w * 0.09) {
                        Image(systemName: "book.fill").font(.system(size: w * 0.19))
                        if w > 70 {
                            Text(title)
                                .font(.system(size: w * 0.14, weight: .bold, design: .serif))
                                .lineLimit(4).minimumScaleFactor(0.75).multilineTextAlignment(.center)
                            Capsule().frame(width: w * 0.26, height: 1)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(w * 0.08)
                    .frame(width: w * 0.94, height: geo.size.height)
                    .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(.white.opacity(0.45)).padding(w * 0.08) }
                    .padding(.leading, w * 0.06)
                }
            }
    }
}

private struct ShelfPlant: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 100, y: size.height / 120)
            let deep = Color(red: 0.08, green: 0.39, blue: 0.32)
            let mint = Color(red: 0.4, green: 0.79, blue: 0.58)
            let stem = CGPoint(x: 50, y: 88)
            let tips = [CGPoint(x: 32, y: 8), CGPoint(x: 80, y: 18), CGPoint(x: 3, y: 40),
                        CGPoint(x: 94, y: 52), CGPoint(x: 51, y: 31), CGPoint(x: 16, y: 65)]
            for (i, tip) in tips.enumerated() {
                var leaf = Path()
                leaf.move(to: stem)
                let y = tip.y + (stem.y - tip.y) * 0.35
                let x = (tip.x + stem.x) / 2
                leaf.addQuadCurve(to: tip, control: CGPoint(x: x - 28, y: y + (tip.x < 50 ? 20 : -20)))
                leaf.addQuadCurve(to: stem, control: CGPoint(x: x + 28, y: y + (tip.x < 50 ? -20 : 20)))
                let light = i.isMultiple(of: 2) ? mint : Color(red: 0.62, green: 0.8, blue: 0.38)
                context.fill(leaf, with: .linearGradient(Gradient(colors: [deep, light]), startPoint: stem, endPoint: tip))
                var vein = Path()
                vein.move(to: stem)
                vein.addQuadCurve(to: tip, control: CGPoint(x: x, y: y))
                context.stroke(vein, with: .color(.white.opacity(0.25)), lineWidth: 1)
            }
            let pot = Path(roundedRect: CGRect(x: 23, y: 81, width: 54, height: 39), cornerRadius: 14)
            context.fill(pot, with: .linearGradient(Gradient(colors: [.orange, Color(red: 1, green: 0.75, blue: 0.48),
                                                                      Color(red: 0.73, green: 0.31, blue: 0.18)]),
                                                    startPoint: CGPoint(x: 23, y: 78), endPoint: CGPoint(x: 75, y: 107)))
            let rim = Path(roundedRect: CGRect(x: 20, y: 78, width: 60, height: 9), cornerRadius: 4)
            context.fill(rim, with: .linearGradient(Gradient(colors: [Color(red: 1, green: 0.76, blue: 0.52), .orange]),
                                                    startPoint: CGPoint(x: 25, y: 78), endPoint: CGPoint(x: 75, y: 90)))
        }
        .shadow(color: .black.opacity(0.2), radius: 2, x: 1, y: 2)
    }
}
