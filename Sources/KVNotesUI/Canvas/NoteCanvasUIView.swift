#if canImport(UIKit)
import KVNotesCore
import SwiftUI
import UIKit

/// One page: the title, the line under it, and the note, all scrolling together.
///
/// The title rides along with the text view's offset instead of sitting inside it, because a text
/// view hides its own subviews from VoiceOver.
///
/// Hardened like the package's other editor: nothing typed here is learned, corrected or suggested
/// by the keyboard.
@MainActor
final class NoteCanvasUIView: UIView {
    static let sideMargin: CGFloat = 20

    let titleView = NoteFieldTextView()
    let bodyView: NoteBodyTextView
    private let titlePlaceholder = UILabel()
    private let bodyPlaceholder = UILabel()
    private var captionView: (UIView & UIContentView)?
    private let layoutManager = NoteCanvasLayoutManager()
    private let textStorage = NSTextStorage()

    private let theme: NoteTheme
    private var styling: NoteCanvasStyling
    private var send: @MainActor (NoteEditorViewModel.Action) -> Void = { _ in }
    private var haptic: @MainActor () -> Void = {}
    var onEditingChange: (Bool) -> Void = { _ in }
    var onScrolledChange: (Bool) -> Void = { _ in }

    /// The text as last agreed with the model. Comparing against it costs nothing while neither
    /// side has changed, where reading `UITextView.text` copies the whole note.
    private var agreedBody = ""
    private var agreedTitle = ""
    private var insets = UIEdgeInsets.zero
    private var laidOutWidth: CGFloat = 0
    private var activeParagraph: NSRange?
    private var lastCaret = 0
    private var pendingEdit: NSRange?
    private var matches: [NSRange] = []
    private var currentMatch: NSRange?
    private var isScrolled = false
    private var isApplying = false
    private var focusesTitleWhenShown = false

    init(theme: NoteTheme) {
        self.theme = theme
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layoutManager.allowsNonContiguousLayout = true
        layoutManager.addTextContainer(container)
        textStorage.addLayoutManager(layoutManager)
        bodyView = NoteBodyTextView(frame: .zero, textContainer: container)
        styling = NoteCanvasStyling(theme: theme, traits: .current)
        super.init(frame: .zero)

        layoutManager.accent = UIColor(theme.accent)
        layoutManager.onAccent = UIColor(theme.onAccent)
        layoutManager.outline = UIColor(theme.secondaryText)

        for view in [titleView, bodyView] as [UITextView] {
            view.hardenForSecrets()
            view.backgroundColor = .clear
            view.tintColor = UIColor(theme.accent)
            view.delegate = self
        }
        bodyView.contentInsetAdjustmentBehavior = .never
        bodyView.alwaysBounceVertical = true
        bodyView.keyboardDismissMode = .interactive
        bodyView.showsVerticalScrollIndicator = false
        titleView.isScrollEnabled = false
        titleView.textContainerInset = .zero
        titleView.textContainer.lineFragmentPadding = 0
        titleView.returnKeyType = .next
        titleView.textColor = UIColor(theme.primaryText)
        for label in [titlePlaceholder, bodyPlaceholder] {
            label.textColor = UIColor(theme.disabledText)
            label.isAccessibilityElement = false
        }

        addSubview(bodyView)
        addSubview(titlePlaceholder)
        addSubview(titleView)
        bodyView.addSubview(bodyPlaceholder)
        // Held by this view, the drag that scrolls the note also works from the title.
        addGestureRecognizer(bodyView.panGestureRecognizer)

        let tap = UITapGestureRecognizer(target: self, action: #selector(tickBox(_:)))
        tap.delegate = self
        bodyView.addGestureRecognizer(tap)

        applyFonts()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.applyFonts()
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in
            view.bodyView.setNeedsDisplay()
            view.layoutManager.invalidateDisplay(
                forCharacterRange: NSRange(location: 0, length: view.textStorage.length)
            )
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: - From the model

    struct Content {
        var title: String
        var body: String
        var caret: Int?
        var matches: [NSRange]
        var currentMatch: NSRange?
        var isEditable: Bool
    }

    func update(
        _ content: Content,
        strings: NoteCanvasStrings,
        insets: UIEdgeInsets,
        send: @escaping @MainActor (NoteEditorViewModel.Action) -> Void,
        haptic: @escaping @MainActor () -> Void
    ) {
        isApplying = true
        defer { isApplying = false }
        self.send = send
        self.haptic = haptic
        titleView.isEditable = content.isEditable
        bodyView.isEditable = content.isEditable
        titlePlaceholder.text = strings.title
        bodyPlaceholder.text = strings.body
        titleView.accessibilityLabel = strings.title
        bodyView.accessibilityLabel = strings.body
        bodyView.taskActionName = strings.toggleTask

        if content.title != agreedTitle {
            agreedTitle = content.title
            titleView.text = content.title
            titleView.font = Self.titleFont(traitCollection)
            titleView.textColor = UIColor(theme.primaryText)
            setNeedsLayout()
        }
        if content.body != agreedBody { replaceBody(with: content.body) }
        if content.matches != matches || content.currentMatch != currentMatch {
            matches = content.matches
            let moved = content.currentMatch != currentMatch
            currentMatch = content.currentMatch
            restyleEverything()
            if moved, let currentMatch { reveal(currentMatch, animated: true) }
        }
        if let caret = content.caret {
            placeCaret(atCharacter: caret)
            Task { send(.caretApplied) }
        }
        updatePlaceholders()
        apply(insets)
    }

    func setCaption(_ configuration: some UIContentConfiguration) {
        if let captionView {
            captionView.configuration = configuration
        } else {
            let view = configuration.makeContentView()
            view.backgroundColor = .clear
            captionView = view
            insertSubview(view, belowSubview: titleView)
        }
        setNeedsLayout()
    }

    /// Asked for before the page is on screen, this waits until it is.
    func focusTitle() {
        focusesTitleWhenShown = !titleView.becomeFirstResponder()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, focusesTitleWhenShown else { return }
        focusTitle()
    }

    /// Starts typing where the note ends.
    func focusBody() {
        guard !bodyView.isFirstResponder else { return }
        bodyView.selectedRange = NSRange(location: textStorage.length, length: 0)
        bodyView.becomeFirstResponder()
        reportSelection()
    }

    /// Writes only the part that differs, so a ticked box neither scrolls the page nor restyles it.
    private func replaceBody(with body: String) {
        let old = textStorage.mutableString
        let new = body as NSString
        var prefix = 0
        let shortest = min(old.length, new.length)
        while prefix < shortest, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < shortest - prefix,
              old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) {
            suffix += 1
        }
        // Never cut an emoji in half.
        if prefix > 0, prefix < new.length { prefix = new.rangeOfComposedCharacterSequence(at: prefix).location }
        if prefix > 0, prefix < old.length { prefix = min(prefix, old.rangeOfComposedCharacterSequence(at: prefix).location) }
        if suffix > 0 {
            let start = new.length - suffix
            let sequence = new.rangeOfComposedCharacterSequence(at: start)
            if sequence.location < start { suffix = new.length - NSMaxRange(sequence) }
        }
        let replaced = NSRange(location: prefix, length: old.length - prefix - suffix)
        let inserted = new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix))

        bodyView.inputDelegate?.textWillChange(bodyView)
        textStorage.replaceCharacters(in: replaced, with: inserted)
        restyle(NSRange(location: prefix, length: (inserted as NSString).length))
        bodyView.inputDelegate?.textDidChange(bodyView)
        agreedBody = body
        updatePlaceholders()
    }

    private func placeCaret(atCharacter offset: Int) {
        let index = agreedBody.index(agreedBody.startIndex, offsetBy: min(max(offset, 0), agreedBody.count))
        let location = NSRange(index..<index, in: agreedBody).location
        lastCaret = location
        bodyView.selectedRange = NSRange(location: location, length: 0)
        updateActiveParagraph()
        reveal(bodyView.selectedRange, animated: false)
    }

    /// Scrolls as little as it takes to bring `range` between the bars. `scrollRangeToVisible`
    /// overshoots when the insets have just changed.
    private func reveal(_ range: NSRange, animated: Bool) {
        guard bounds.height > 0, NSMaxRange(range) <= textStorage.length,
              let start = bodyView.position(from: bodyView.beginningOfDocument, offset: range.location),
              let end = bodyView.position(from: start, offset: range.length) else { return }
        bodyView.layoutIfNeeded()
        let rect = bodyView.caretRect(for: start).union(bodyView.caretRect(for: end)).insetBy(dx: 0, dy: -8)
        let top = bodyView.contentOffset.y + insets.top
        let bottom = bodyView.contentOffset.y + bounds.height - insets.bottom
        var offset = bodyView.contentOffset
        if rect.maxY > bottom { offset.y += rect.maxY - bottom } else if rect.minY < top { offset.y += rect.minY - top }
        guard offset != bodyView.contentOffset, rect.minY.isFinite else { return }
        bodyView.setContentOffset(offset, animated: animated)
    }

    // MARK: - Look

    private static func titleFont(_ traits: UITraitCollection) -> UIFont {
        UIFontMetrics(forTextStyle: .title1).scaledFont(for: .systemFont(ofSize: 28, weight: .bold), compatibleWith: traits)
    }

    private func applyFonts() {
        styling = NoteCanvasStyling(theme: theme, traits: traitCollection)
        titleView.font = Self.titleFont(traitCollection)
        titlePlaceholder.font = titleView.font
        bodyPlaceholder.font = styling.bodyFont
        restyleEverything()
        bodyView.typingAttributes = styling.plainAttributes
        setNeedsLayout()
    }

    private func restyleEverything() {
        restyle(NSRange(location: 0, length: textStorage.length))
    }

    private func restyle(_ range: NSRange) {
        styling.apply(
            to: textStorage,
            range: range,
            active: activeParagraph,
            matches: matches,
            current: currentMatch
        )
        bodyView.typingAttributes = styling.typingAttributes(for: marker(at: bodyView.selectedRange.location))
    }

    private func updatePlaceholders() {
        titlePlaceholder.isHidden = !titleView.text.isEmpty
        bodyPlaceholder.isHidden = textStorage.length > 0
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        bodyView.frame = bounds
        layoutHeader()
    }

    private func apply(_ insets: UIEdgeInsets) {
        guard insets != self.insets else { return }
        let rested = bodyView.contentOffset.y <= -self.insets.top + 0.5
        self.insets = insets
        bodyView.contentInset = insets
        if rested { bodyView.contentOffset.y = -insets.top }
        if bodyView.isFirstResponder { reveal(bodyView.selectedRange, animated: true) }
        positionHeader()
    }

    private func layoutHeader() {
        let width = bounds.width - 2 * Self.sideMargin
        guard width > 0 else { return }
        let rested = bodyView.contentOffset.y <= -insets.top + 0.5
        let fitting = CGSize(width: width, height: .greatestFiniteMagnitude)
        let titleHeight = ceil(max(titleView.sizeThatFits(fitting).height, titlePlaceholder.sizeThatFits(fitting).height))
        titleView.bounds.size = CGSize(width: width, height: titleHeight)
        let captionHeight = captionView.map {
            ceil($0.systemLayoutSizeFitting(
                CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height)
        } ?? 0
        captionView?.bounds.size = CGSize(width: width, height: captionHeight)

        let top = titleHeight + 6 + captionHeight + 22
        let inset = UIEdgeInsets(top: top, left: Self.sideMargin, bottom: 24, right: Self.sideMargin)
        if bodyView.textContainerInset != inset { bodyView.textContainerInset = inset }
        let placeholder = bodyPlaceholder.sizeThatFits(fitting)
        let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        bodyPlaceholder.frame = CGRect(
            x: isRightToLeft ? bounds.width - Self.sideMargin - placeholder.width : Self.sideMargin,
            y: top,
            width: placeholder.width,
            height: placeholder.height
        )
        if rested, laidOutWidth != bounds.width { bodyView.contentOffset.y = -insets.top }
        laidOutWidth = bounds.width
        positionHeader()
    }

    private func positionHeader() {
        let y = -bodyView.contentOffset.y
        titleView.frame = CGRect(origin: CGPoint(x: Self.sideMargin, y: y), size: titleView.bounds.size)
        titlePlaceholder.frame = titleView.frame
        if let captionView {
            captionView.frame = CGRect(
                origin: CGPoint(x: Self.sideMargin, y: titleView.frame.maxY + 6),
                size: captionView.bounds.size
            )
        }
    }

    // MARK: - Caret

    private func marker(at location: Int) -> NoteLineMarker? {
        let text = textStorage.mutableString
        guard text.length > 0 else { return nil }
        let line = text.lineRange(for: NSRange(location: min(location, text.length), length: 0))
        return NoteLineMarker.find(in: text, line: line)
    }

    /// The characters of a marker cannot be seen, so the caret never stops among them.
    private func keepCaretOutOfMarker() {
        let selection = bodyView.selectedRange
        guard selection.length == 0, let marker = marker(at: selection.location) else { return }
        let end = NSMaxRange(marker.range)
        guard selection.location >= marker.range.location, selection.location < end else { return }
        let lineStart = marker.range.location - marker.indentation
        // Moving back from the first letter goes to the line above, not into the marker.
        let isMovingBack = lastCaret == end && selection.location == end - 1 && lineStart > 0
        bodyView.selectedRange = NSRange(location: isMovingBack ? lineStart - 1 : end, length: 0)
    }

    private func updateActiveParagraph() {
        let text = textStorage.mutableString
        let selection = bodyView.selectedRange
        let paragraph = bodyView.isFirstResponder && NSMaxRange(selection) <= text.length
            ? text.lineRange(for: selection)
            : nil
        guard paragraph != activeParagraph else { return }
        let previous = activeParagraph
        activeParagraph = paragraph
        guard bodyView.markedTextRange == nil else { return }
        if let previous, previous.location <= text.length { restyle(previous) }
        if let paragraph { restyle(paragraph) }
    }

    private func reportSelection() {
        guard let range = Range(bodyView.selectedRange, in: agreedBody) else { return }
        let lower = agreedBody.distance(from: agreedBody.startIndex, to: range.lowerBound)
        let length = agreedBody.distance(from: range.lowerBound, to: range.upperBound)
        send(.setSelection(lower..<lower + length))
    }

    // MARK: - Boxes

    private func task(at point: CGPoint) -> NoteLineMarker? {
        guard textStorage.length > 0 else { return nil }
        let inset = bodyView.textContainerInset
        let inContainer = CGPoint(x: point.x - inset.left, y: point.y - inset.top)
        let glyph = layoutManager.glyphIndex(for: inContainer, in: bodyView.textContainer)
        guard let marker = marker(at: layoutManager.characterIndexForGlyph(at: glyph)),
              case .task = marker.kind,
              let box = layoutManager.markRect(forCharacterRange: marker.range),
              box.insetBy(dx: -11, dy: -11).contains(inContainer)
        else { return nil }
        return marker
    }

    @objc private func tickBox(_ tap: UITapGestureRecognizer) {
        guard let marker = task(at: tap.location(in: bodyView)) else { return }
        toggle(marker)
    }

    fileprivate func toggle(_ marker: NoteLineMarker) {
        haptic()
        let before = textStorage.mutableString.substring(to: marker.range.location)
        send(.toggleTask(line: before.components(separatedBy: .newlines).count - 1))
    }

    fileprivate func tasks() -> [(marker: NoteLineMarker, text: String)] {
        let text = textStorage.mutableString
        var tasks: [(NoteLineMarker, String)] = []
        var location = 0
        while location < text.length {
            let line = text.lineRange(for: NSRange(location: location, length: 0))
            if let marker = NoteLineMarker.find(in: text, line: line), case .task = marker.kind {
                let start = NSMaxRange(marker.range)
                let words = text.substring(with: NSRange(location: start, length: NSMaxRange(line) - start))
                tasks.append((marker, words.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            location = NSMaxRange(line)
        }
        return tasks
    }
}

// MARK: - Typing

extension NoteCanvasUIView: UITextViewDelegate {
    func textViewDidBeginEditing(_ textView: UITextView) {
        updateActiveParagraph()
        onEditingChange(true)
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        updateActiveParagraph()
        onEditingChange(titleView.isFirstResponder || bodyView.isFirstResponder)
    }

    func textViewDidChange(_ textView: UITextView) {
        updatePlaceholders()
        if textView === titleView {
            agreedTitle = titleView.text
            send(.setTitle(agreedTitle))
            setNeedsLayout()
            return
        }
        // Letters still being composed belong to the keyboard; touching their attributes would
        // end the composition.
        if bodyView.markedTextRange == nil {
            let caret = bodyView.selectedRange
            activeParagraph = textStorage.mutableString.lineRange(for: caret)
            restyle(pendingEdit.map { NSUnionRange($0, caret) } ?? caret)
            pendingEdit = nil
        }
        agreedBody = textStorage.string
        send(.setBody(agreedBody))
        reportSelection()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard textView === bodyView, !isApplying, bodyView.markedTextRange == nil else { return }
        // A keystroke moves the caret before it reports the text; the two are reported together.
        guard textStorage.length == (agreedBody as NSString).length else { return }
        keepCaretOutOfMarker()
        lastCaret = bodyView.selectedRange.location
        updateActiveParagraph()
        reportSelection()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        if textView === titleView { return allowTitle(range, text) }

        if text == "\n", let characters = characterRange(range),
           let result = MarkdownListContinuation.continueOrExitList(in: agreedBody, selection: characters) {
            rewrite(result.text, caret: result.caretOffset)
            return false
        }
        // Deleting back into a marker takes the whole marker, so a list line becomes a plain one.
        if text.isEmpty, range.length == 1, let marker = marker(at: range.location),
           NSLocationInRange(range.location, marker.range), NSMaxRange(range) == NSMaxRange(marker.range),
           let characters = characterRange(NSRange(location: NSMaxRange(range), length: 0)) {
            let result = MarkdownInsertion.clearLineStyle(in: agreedBody, selection: characters)
            rewrite(result.text, caret: result.caretOffset)
            return false
        }
        pendingEdit = NSRange(location: range.location, length: (text as NSString).length)
        return true
    }

    /// The title is one line: Return moves on to the note, and pasted breaks become spaces.
    private func allowTitle(_ range: NSRange, _ text: String) -> Bool {
        guard text.contains(where: \.isNewline) else { return true }
        if text == "\n" {
            focusBody()
        } else if let position = Range(range, in: titleView.text) {
            let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            titleView.text.replaceSubrange(position, with: line)
            textViewDidChange(titleView)
        }
        return false
    }

    private func characterRange(_ range: NSRange) -> Range<Int>? {
        guard let range = Range(range, in: agreedBody) else { return nil }
        let lower = agreedBody.distance(from: agreedBody.startIndex, to: range.lowerBound)
        return lower..<lower + agreedBody.distance(from: range.lowerBound, to: range.upperBound)
    }

    private func rewrite(_ body: String, caret: Int) {
        isApplying = true
        replaceBody(with: body)
        placeCaret(atCharacter: caret)
        isApplying = false
        send(.applyContinuation(text: body, caretOffset: caret))
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === bodyView else { return }
        positionHeader()
        let scrolled = scrollView.contentOffset.y + insets.top > 8
        guard scrolled != isScrolled else { return }
        isScrolled = scrolled
        onScrolledChange(scrolled)
    }
}

extension NoteCanvasUIView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        task(at: touch.location(in: bodyView)) != nil
    }

    /// Ticking a box must not also put the caret beside it and raise the keyboard.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        other is UITapGestureRecognizer
    }
}

// MARK: - Text views

extension UITextView {
    /// Nothing typed into a note may be learned, corrected or completed by the keyboard.
    func hardenForSecrets() {
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        inlinePredictionType = .no
        textContentType = nil
        adjustsFontForContentSizeCategory = false
    }
}

/// Undo belongs to the model, which also knows about ticked boxes and list keys. The system's own
/// history would replay edits over text that has changed under it.
class NoteFieldTextView: UITextView {
    override var undoManager: UndoManager? { nil }
}

final class NoteBodyTextView: NoteFieldTextView {
    /// "Mark %@ as done or not done", already in the reader's language.
    var taskActionName: (String) -> String = { $0 }

    /// VoiceOver cannot tap a painted box, so each one is an action.
    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            guard let canvas = superview as? NoteCanvasUIView else { return nil }
            return canvas.tasks().map { task in
                UIAccessibilityCustomAction(name: taskActionName(task.text)) { [weak canvas] _ in
                    canvas?.toggle(task.marker)
                    return true
                }
            }
        }
        set {}
    }
}
#endif
