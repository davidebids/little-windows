import CoreText
import UIKit

/// Framesetter pagination preserves complete notes, including a single note
/// longer than one page. No summary truncation is applied to exported facts.
@MainActor
final class ReportPDFLayout {
    static let pageBounds = CGRect(x: 0, y: 0, width: 612, height: 792)
    let title: String
    let context: UIGraphicsPDFRendererContext
    let bounds: CGRect
    var y: CGFloat = 44
    private var page = 0
    let margin: CGFloat = 44
    var width: CGFloat { bounds.width - 2 * margin }
    var bottom: CGFloat { bounds.height - 70 }

    enum Theme {
        static let accent = UIColor.systemIndigo.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        static let ink = UIColor(red: 0.14, green: 0.14, blue: 0.23, alpha: 1)
        static let muted = UIColor(red: 0.40, green: 0.40, blue: 0.48, alpha: 1)
        static let lavender = UIColor(red: 0.95, green: 0.94, blue: 1, alpha: 1)
        static let surface = UIColor(red: 0.98, green: 0.98, blue: 0.99, alpha: 1)
        static let line = UIColor(red: 0.88, green: 0.87, blue: 0.94, alpha: 1)
    }

    init(context: UIGraphicsPDFRendererContext, title: String) {
        self.title = title
        self.context = context
        self.bounds = Self.pageBounds
    }

    func beginPage() {
        context.beginPage()
        page += 1
        y = margin
        if page > 1 {
            fixed("Little Windows", rect: CGRect(x: margin, y: y, width: 200, height: 15),
                  font: font(10, bold: true), color: Theme.accent)
            fixed("\(title) / continued", rect: CGRect(x: margin + 235, y: y, width: width - 235, height: 15),
                  font: font(9), color: Theme.muted, alignment: .right)
            y += 24
        }
    }

    func ensureRoom(_ height: CGFloat) {
        if y + height > bottom {
            footer()
            beginPage()
        }
    }

    func space(_ amount: CGFloat) { y += amount }

    func brandLogo(in iconRect: CGRect) {
        if let logo = UIImage(named: "BrandLogo") {
            context.cgContext.saveGState()
            UIBezierPath(roundedRect: iconRect, cornerRadius: iconRect.width / 4).addClip()
            logo.draw(in: iconRect)
            context.cgContext.restoreGState()
        }
    }

    func brandHeader(subtitle: String) {
        let rect = CGRect(x: margin, y: y, width: width, height: 86)
        card(rect, fill: Theme.lavender, radius: 18)
        let iconRect = CGRect(x: rect.minX + 16, y: rect.minY + 22, width: 48, height: 48)
        brandLogo(in: iconRect)
        let x = rect.minX + 78
        fixed("Little Windows", rect: CGRect(x: x, y: rect.minY + 18, width: width - 96, height: 18),
              font: font(12, bold: true), color: Theme.accent)
        fixed(title, rect: CGRect(x: x, y: rect.minY + 36, width: width - 96, height: 32),
              font: font(24, bold: true), color: Theme.ink)
        fixed(subtitle, rect: CGRect(x: x, y: rect.minY + 67, width: width - 96, height: 16),
              font: font(9), color: Theme.muted)
        y = rect.maxY + 10
    }

    func attributed(
        _ text: String, size: CGFloat, bold: Bool = false, muted: Bool = false, color: UIColor? = nil
    ) -> NSMutableAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        style.paragraphSpacing = 2
        style.lineBreakMode = .byWordWrapping
        return NSMutableAttributedString(string: text, attributes: [
            .font: font(size, bold: bold), .foregroundColor: color ?? (muted ? Theme.muted : Theme.ink),
            .paragraphStyle: style
        ])
    }

    func flow(_ attributed: NSAttributedString, inset: CGFloat = 0, fill: UIColor? = nil) {
        let textWidth = width - inset * 2
        let fullHeight = measured(attributed, width: textWidth) + inset * 2 + 7
        if fullHeight < 580 { ensureRoom(fullHeight) }
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        var offset = 0
        while offset < attributed.length {
            ensureRoom(min(fullHeight, 40 + inset * 2))
            let remaining = CFRange(location: offset, length: attributed.length - offset)
            let available = CGRect(x: margin + inset, y: bounds.height - bottom + inset,
                                   width: textWidth, height: bottom - y - inset * 2)
            let frame = CTFramesetterCreateFrame(framesetter, remaining, CGPath(rect: available, transform: nil), nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            guard visible.length > 0 else { return }
            let used = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter, visible, nil, CGSize(width: textWidth, height: .greatestFiniteMagnitude), nil
            )
            let blockHeight = ceil(used.height) + inset * 2
            if let fill {
                card(CGRect(x: margin, y: y, width: width, height: blockHeight), fill: fill)
            }
            let cg = context.cgContext
            cg.saveGState()
            cg.textMatrix = .identity
            cg.translateBy(x: 0, y: bounds.height)
            cg.scaleBy(x: 1, y: -1)
            CTFrameDraw(frame, cg)
            cg.restoreGState()
            y += blockHeight + (fill == nil ? 5 : 8)
            offset += visible.length
            if offset < attributed.length {
                footer()
                beginPage()
            }
        }
    }

    func footer() {
        Theme.line.setFill()
        UIRectFill(CGRect(x: margin, y: bounds.height - 55, width: width, height: 0.5))
        let text = "Little Windows \(title.lowercased()) | Page \(page)"
        (text as NSString).draw(at: CGPoint(x: margin, y: bounds.height - 44), withAttributes: [
            .font: font(8), .foregroundColor: Theme.muted
        ])
    }

    func card(_ rect: CGRect, fill: UIColor, radius: CGFloat = 11) {
        let path = UIBezierPath(roundedRect: rect, cornerRadius: radius)
        fill.setFill()
        path.fill()
        Theme.line.withAlphaComponent(0.55).setStroke()
        path.lineWidth = 0.5
        path.stroke()
    }

    func font(_ size: CGFloat, bold: Bool = false) -> UIFont {
        let font = UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        guard let rounded = font.fontDescriptor.withDesign(.rounded) else { return font }
        return UIFont(descriptor: rounded, size: size)
    }

    func measured(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                              options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
    }

    func fixed(
        _ text: String, rect: CGRect, font: UIFont, color: UIColor, alignment: NSTextAlignment = .left
    ) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        (text as NSString).draw(in: rect, withAttributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style
        ])
    }
}
