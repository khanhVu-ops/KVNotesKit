#if canImport(UIKit)
import KVNotesCore
import UIKit

/// Paints the boxes, dots and quote bars the text only spells out.
final class NoteCanvasLayoutManager: NSLayoutManager {
    static let boxSize: CGFloat = 22

    var accent: UIColor = .tintColor
    var onAccent: UIColor = .black
    var outline: UIColor = .secondaryLabel

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, storage.length > 0 else { return }
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)

        storage.enumerateAttribute(.noteMark, in: characters) { value, range, _ in
            guard let mark = value as? NoteMark, let slot = markRect(forCharacterRange: range) else { return }
            draw(
                mark.kind,
                in: slot.offsetBy(dx: origin.x, dy: origin.y),
                isRightToLeft: isRightToLeft(at: range.location)
            )
        }
        storage.enumerateAttribute(.noteQuote, in: characters) { value, range, _ in
            guard value != nil else { return }
            let isRightToLeft = isRightToLeft(at: range.location)
            enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil)) {
                rect, _, _, _, _ in
                let x = isRightToLeft ? rect.maxX - 3 : rect.minX
                self.accent.withAlphaComponent(0.7).setFill()
                UIBezierPath(rect: CGRect(x: x + origin.x, y: rect.minY + origin.y, width: 3, height: rect.height)).fill()
            }
        }
    }

    /// Where a line's box or dot goes, centred on the letters beside it. In container coordinates.
    func markRect(forCharacterRange range: NSRange) -> CGRect? {
        guard let storage = textStorage, let container = textContainers.first, range.length > 0 else { return nil }
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        let line = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let baseline = line.minY + location(forGlyphAt: glyphs.location).y
        let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
        let middle = baseline - (font?.capHeight ?? Self.boxSize / 2) / 2
        let x: CGFloat
        if isRightToLeft(at: range.location) {
            // The marker's stretched space reaches past the margin here, so its glyphs cannot say
            // where it starts. The line's own indent can.
            let style = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let mark = storage.attribute(.noteMark, at: range.location, effectiveRange: nil) as? NoteMark
            let slot = mark?.kind == .bullet ? NoteCanvasStyling.bulletSlot : NoteCanvasStyling.boxSlot
            x = line.maxX - max(0, (style?.headIndent ?? slot) - slot) - Self.boxSize
        } else {
            x = boundingRect(forGlyphRange: glyphs, in: container).minX
        }
        return CGRect(
            x: x,
            y: middle - Self.boxSize / 2,
            width: Self.boxSize,
            height: Self.boxSize
        )
    }

    private func isRightToLeft(at character: Int) -> Bool {
        let style = textStorage?.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle
        return style?.baseWritingDirection == .rightToLeft
    }

    private func draw(_ kind: NoteMark.Kind, in rect: CGRect, isRightToLeft: Bool) {
        switch kind {
        case .bullet:
            outline.setFill()
            UIBezierPath(ovalIn: CGRect(x: isRightToLeft ? rect.midX + 2 : rect.midX - 8, y: rect.midY - 3, width: 6, height: 6)).fill()
        case .openBox:
            let box = UIBezierPath(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 5.5)
            box.lineWidth = 1.5
            outline.setStroke()
            box.stroke()
        case .checkedBox:
            accent.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: 6).fill()
            let tick = UIBezierPath()
            tick.move(to: CGPoint(x: rect.minX + 6.2, y: rect.midY + 0.4))
            tick.addLine(to: CGPoint(x: rect.minX + 9.6, y: rect.midY + 3.8))
            tick.addLine(to: CGPoint(x: rect.maxX - 5.8, y: rect.midY - 3.8))
            tick.lineWidth = 2
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            onAccent.setStroke()
            tick.stroke()
        }
    }
}
#endif
