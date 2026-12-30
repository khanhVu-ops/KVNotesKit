#if canImport(UIKit)
import KVNotesCore
import UIKit

extension NSAttributedString.Key {
    /// A box or a dot drawn where the line's Markdown marker is written.
    static let noteMark = NSAttributedString.Key("KVNotesKit.mark")
    /// The bar beside a quoted paragraph.
    static let noteQuote = NSAttributedString.Key("KVNotesKit.quote")
}

/// The value behind `.noteMark`. An object, because attributed strings compare attributes with
/// `isEqual`.
final class NoteMark: NSObject {
    enum Kind { case openBox, checkedBox, bullet }

    let kind: Kind

    init(_ kind: Kind) { self.kind = kind }

    override func isEqual(_ object: Any?) -> Bool { (object as? NoteMark)?.kind == kind }
    override var hash: Int { kind.hashValue }
}

/// Makes the note's own Markdown look like the thing it describes, one line at a time.
///
/// The text is never changed. `- [ ] ` stays in the note, drawn in clear ink and stretched to the
/// width of the box painted over it; `# ` shrinks to nothing in front of a larger line. Bold and
/// the rest show their markers only in the paragraph the caret is in, where they can be edited.
///
/// Attributes are built once per type size, so a keystroke costs the line it landed on and no more.
@MainActor
final class NoteCanvasStyling {
    /// Room a box takes in front of its words, and a bullet or a quote bar in front of theirs.
    nonisolated static let boxSlot: CGFloat = 34
    nonisolated static let bulletSlot: CGFloat = 20
    nonisolated static let quoteSlot: CGFloat = 16

    let bodyFont: UIFont
    private let headingFonts: [UIFont]
    private let theme: NoteTheme
    private let primary: UIColor
    private let tertiary: UIColor
    private let base: [NSAttributedString.Key: Any]
    private let hidden: [NSAttributedString.Key: Any]
    private let spaceWidth: CGFloat
    private var markerWidths: [String: CGFloat] = [:]

    init(theme: NoteTheme, traits: UITraitCollection) {
        self.theme = theme
        primary = UIColor(theme.primaryText)
        tertiary = UIColor(theme.disabledText)
        bodyFont = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        headingFonts = [(UIFont.TextStyle.title2, 22.0), (.title3, 19.0), (.headline, 17.0)].map { style, size in
            UIFontMetrics(forTextStyle: style).scaledFont(
                for: .systemFont(ofSize: size, weight: .semibold),
                compatibleWith: traits
            )
        }
        hidden = [.font: UIFont.systemFont(ofSize: 0.1), .foregroundColor: UIColor.clear]
        base = [
            .font: bodyFont,
            .foregroundColor: primary,
            .paragraphStyle: Self.paragraph(after: 6)
        ]
        spaceWidth = (" " as NSString).size(withAttributes: [.font: bodyFont]).width
    }

    var plainAttributes: [NSAttributedString.Key: Any] { base }

    /// Restyles every line `range` touches. `active` is the paragraph being edited, if any.
    func apply(
        to storage: NSTextStorage,
        range: NSRange,
        active: NSRange?,
        matches: [NSRange] = [],
        current: NSRange? = nil
    ) {
        let text = storage.mutableString
        guard text.length > 0 else { return }
        let start = min(range.location, text.length)
        let target = text.lineRange(for: NSRange(location: start, length: min(range.length, text.length - start)))
        guard target.length > 0 else { return }

        storage.beginEditing()
        var location = target.location
        while location < NSMaxRange(target) {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            style(line, in: storage, text: text, isActive: active.map { NSLocationInRange(location, $0) } ?? false)
            location = NSMaxRange(line)
        }
        for match in matches where NSIntersectionRange(match, target).length > 0 {
            let isCurrent = match == current
            storage.addAttribute(
                .backgroundColor,
                value: UIColor(theme.accent).withAlphaComponent(isCurrent ? 1 : 0.28),
                range: match
            )
            if isCurrent { storage.addAttribute(.foregroundColor, value: UIColor(theme.onAccent), range: match) }
        }
        storage.endEditing()
    }

    /// What the next character typed on this line should look like.
    func typingAttributes(for marker: NoteLineMarker?) -> [NSAttributedString.Key: Any] {
        guard let marker else { return base }
        return lineAttributes(for: marker)
    }

    private func style(_ line: NSRange, in storage: NSTextStorage, text: NSString, isActive: Bool) {
        let marker = NoteLineMarker.find(in: text, line: line)
        let attributes = marker.map(lineAttributes) ?? base
        storage.setAttributes(attributes, range: line)
        if let marker {
            styleMarker(marker, in: storage, text: text)
            alignToWords(line, after: marker, in: storage, text: text)
        }

        let markerEnd = marker.map { NSMaxRange($0.range) } ?? line.location
        for span in NoteSyntaxHighlighting.spans(in: text, range: line) where span.range.location >= markerEnd {
            styleInline(span, in: storage, isActive: isActive, font: attributes[.font] as? UIFont ?? bodyFont)
        }
    }

    /// The words decide which side a line starts on. Left to itself, the `x` of a ticked box is a
    /// Latin letter, and would turn a line of Arabic around.
    private func alignToWords(_ line: NSRange, after marker: NoteLineMarker, in storage: NSTextStorage, text: NSString) {
        let start = NSMaxRange(marker.range)
        guard text.substring(with: NSRange(location: start, length: NSMaxRange(line) - start)).isRightToLeftText,
              let style = storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle,
              let mirrored = style.mutableCopy() as? NSMutableParagraphStyle
        else { return }
        mirrored.baseWritingDirection = .rightToLeft
        storage.addAttribute(.paragraphStyle, value: mirrored, range: line)
    }

    private func lineAttributes(for marker: NoteLineMarker) -> [NSAttributedString.Key: Any] {
        var attributes = base
        let indentation = CGFloat(marker.indentation) * spaceWidth
        switch marker.kind {
        case .heading(let level):
            attributes[.font] = headingFonts[min(level, headingFonts.count) - 1]
            attributes[.paragraphStyle] = Self.paragraph(before: level == 1 ? 14 : 10, after: 6)
        case .task(let isDone):
            attributes[.paragraphStyle] = Self.paragraph(after: 14, hanging: indentation + Self.boxSlot)
            if isDone {
                attributes[.foregroundColor] = tertiary
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
        case .bullet:
            attributes[.paragraphStyle] = Self.paragraph(after: 8, hanging: indentation + Self.bulletSlot)
        case .quote:
            attributes[.paragraphStyle] = Self.paragraph(after: 6, hanging: Self.quoteSlot)
            attributes[.foregroundColor] = UIColor(theme.secondaryText)
            attributes[.noteQuote] = true
        }
        return attributes
    }

    private func styleMarker(_ marker: NoteLineMarker, in storage: NSTextStorage, text: NSString) {
        switch marker.kind {
        case .heading:
            storage.addAttributes(hidden, range: marker.range)
        case .task(let isDone):
            stretch(marker, to: Self.boxSlot, in: storage, text: text)
            storage.addAttribute(.noteMark, value: NoteMark(isDone ? .checkedBox : .openBox), range: marker.range)
        case .bullet:
            stretch(marker, to: Self.bulletSlot, in: storage, text: text)
            storage.addAttribute(.noteMark, value: NoteMark(.bullet), range: marker.range)
        case .quote:
            stretch(marker, to: Self.quoteSlot, in: storage, text: text)
        }
    }

    /// Clear ink, and exactly as wide as what is drawn over it whatever the marker's own letters
    /// measure.
    private func stretch(_ marker: NoteLineMarker, to slot: CGFloat, in storage: NSTextStorage, text: NSString) {
        let written = text.substring(with: marker.range)
        let width = markerWidths[written] ?? (written as NSString).size(withAttributes: [.font: bodyFont]).width
        markerWidths[written] = width
        storage.addAttributes(
            [.font: bodyFont, .foregroundColor: UIColor.clear, .strikethroughStyle: 0],
            range: marker.range
        )
        storage.addAttribute(
            .kern,
            value: slot - width,
            range: NSRange(location: NSMaxRange(marker.range) - 1, length: 1)
        )
    }

    private func styleInline(_ span: NoteStyleSpan, in storage: NSTextStorage, isActive: Bool, font: UIFont) {
        switch span.kind {
        case .syntax:
            if isActive {
                storage.addAttribute(.foregroundColor, value: tertiary, range: span.range)
            } else {
                storage.addAttributes(hidden, range: span.range)
            }
        case .bold: storage.addAttribute(.font, value: Self.font(font, adding: .traitBold), range: span.range)
        case .italic: storage.addAttribute(.font, value: Self.font(font, adding: .traitItalic), range: span.range)
        case .strikethrough:
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: span.range)
        case .inlineCode:
            storage.addAttributes(
                [
                    .font: UIFont.monospacedSystemFont(ofSize: font.pointSize * 0.94, weight: .regular),
                    .backgroundColor: UIColor(theme.elevatedCard)
                ],
                range: span.range
            )
        case .secretFence: storage.addAttribute(.foregroundColor, value: tertiary, range: span.range)
        case .heading, .quote, .taskMarker: break
        }
    }

    private static func font(_ font: UIFont, adding trait: UIFontDescriptor.SymbolicTraits) -> UIFont {
        let traits = font.fontDescriptor.symbolicTraits.union(trait)
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(traits) else { return font }
        return UIFont(descriptor: descriptor, size: font.pointSize)
    }

    private static func paragraph(
        before: CGFloat = 0,
        after: CGFloat,
        hanging: CGFloat = 0
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = .natural
        style.lineSpacing = 2
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        style.headIndent = hanging
        return style
    }
}
#endif
