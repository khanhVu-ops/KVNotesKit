#if canImport(UIKit)
import KVNotesCore
import UIKit
import XCTest
@testable import KVNotesUI

@MainActor
final class NoteCanvasTests: XCTestCase {
    private var sent: [NoteEditorViewModel.Action] = []

    private func canvas(_ body: String, title: String = "Trip") -> NoteCanvasUIView {
        let view = NoteCanvasUIView(theme: .preview)
        view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        show(body, title: title, in: view)
        view.layoutIfNeeded()
        return view
    }

    private func show(_ body: String, title: String = "Trip", caret: Int? = nil, in view: NoteCanvasUIView) {
        view.update(
            .init(title: title, body: body, caret: caret, matches: [], currentMatch: nil, isEditable: true),
            strings: NoteCanvasStrings(title: "Title", body: "Note", toggleTask: { $0 }),
            insets: UIEdgeInsets(top: 100, left: 0, bottom: 34, right: 0),
            send: { [weak self] in self?.sent.append($0) },
            haptic: {}
        )
    }

    private func attribute(_ key: NSAttributedString.Key, at index: Int, in view: NoteCanvasUIView) -> Any? {
        view.bodyView.textStorage.attribute(key, at: index, effectiveRange: nil)
    }

    private func backspace(at location: Int, in view: NoteCanvasUIView) -> Bool {
        view.textView(
            view.bodyView,
            shouldChangeTextIn: NSRange(location: location - 1, length: 1),
            replacementText: ""
        )
    }

    func testTheKeyboardLearnsNothing() {
        let view = canvas("")
        for field in [view.titleView, view.bodyView] as [UITextView] {
            XCTAssertEqual(field.autocorrectionType, .no)
            XCTAssertEqual(field.spellCheckingType, .no)
            XCTAssertEqual(field.smartQuotesType, .no)
            XCTAssertEqual(field.inlinePredictionType, .no)
            XCTAssertNil(field.undoManager)
        }
    }

    func testMarkersAreDrawnOverAndTheTextStaysAsWritten() {
        let body = "# One\n- [ ] Two\n- [x] Three\nFour"
        let view = canvas(body)
        XCTAssertEqual(view.bodyView.text, body)
        XCTAssertEqual((attribute(.noteMark, at: 6, in: view) as? NoteMark)?.kind, .openBox)
        XCTAssertEqual((attribute(.noteMark, at: 16, in: view) as? NoteMark)?.kind, .checkedBox)
        XCTAssertNotNil(attribute(.strikethroughStyle, at: 23, in: view))
        XCTAssertNil(attribute(.strikethroughStyle, at: 29, in: view))
        let heading = attribute(.font, at: 2, in: view) as? UIFont
        let plain = attribute(.font, at: 29, in: view) as? UIFont
        XCTAssertGreaterThan(heading?.pointSize ?? 0, plain?.pointSize ?? 0)
    }

    /// Both boxes take the same room, so ticking one does not nudge its words.
    func testWordsStartAtTheSamePlaceWhetherTickedOrNot() {
        let view = canvas("- [ ] Two\n- [x] Two\n  \n- Two")
        let layout = view.bodyView.layoutManager
        layout.ensureLayout(for: view.bodyView.textContainer)
        let open = layout.location(forGlyphAt: 6).x
        let done = layout.location(forGlyphAt: 16).x
        XCTAssertEqual(open, NoteCanvasStyling.boxSlot, accuracy: 0.5)
        XCTAssertEqual(open, done, accuracy: 0.5)
    }

    /// Arabic starts at the right margin: the box against it, the words one slot in, ticked or not.
    func testRightToLeftBoxesSitAtTheRightMargin() throws {
        let body = "- [ ] استعارة الكاميرا\n- [x] استلام الخاتم\n- الموعد"
        let view = canvas(body)
        let layout = try XCTUnwrap(view.bodyView.layoutManager as? NoteCanvasLayoutManager)
        let width = view.bodyView.textContainer.size.width
        layout.ensureLayout(for: view.bodyView.textContainer)
        var firstLetters: [CGFloat] = []
        var start = 0
        for line in body.components(separatedBy: "\n") {
            let range = NSRange(location: start, length: (line as NSString).length)
            let marker = try XCTUnwrap(NoteLineMarker.find(in: body as NSString, line: range))
            let box = try XCTUnwrap(layout.markRect(forCharacterRange: marker.range))
            XCTAssertEqual(box.maxX, width, accuracy: 0.5, line)
            // Every line opens with the same letter, so its left edge can be compared.
            firstLetters.append(layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: NSMaxRange(marker.range))).x)
            start = NSMaxRange(range) + 1
        }
        XCTAssertEqual(firstLetters[0], firstLetters[1], accuracy: 0.5)
        XCTAssertLessThan(firstLetters[0], width - NoteCanvasStyling.boxSlot)
        XCTAssertGreaterThan(firstLetters[0], width - NoteCanvasStyling.boxSlot - 12)
        XCTAssertEqual(firstLetters[2] - firstLetters[0], NoteCanvasStyling.boxSlot - NoteCanvasStyling.bulletSlot, accuracy: 0.5)
    }

    func testTickingChangesOneLetterAndKeepsThePlace() {
        let long = (0..<200).map { "- [ ] Item \($0)" }.joined(separator: "\n")
        let view = canvas(long)
        view.bodyView.layoutManager.ensureLayout(for: view.bodyView.textContainer)
        view.bodyView.contentOffset.y = 1_500
        show(NoteMarkdownBlock.togglingTask(atLine: 50, in: long), in: view)
        view.layoutIfNeeded()
        XCTAssertEqual(view.bodyView.contentOffset.y, 1_500)
        XCTAssertTrue(view.bodyView.text.contains("- [x] Item 50\n"))
    }

    func testReplacingNeverCutsAnEmojiInHalf() {
        let view = canvas("a👍🏽b")
        for body in ["a👍🏿b", "a👍b", "👍🏿", "", "👨‍👩‍👧x", "👨‍👩‍👦x"] {
            show(body, in: view)
            XCTAssertEqual(view.bodyView.text, body)
        }
    }

    func testDeletingBackIntoABoxLeavesAPlainLine() {
        let view = canvas("One\n- [ ] Two")
        XCTAssertFalse(backspace(at: 10, in: view))
        XCTAssertEqual(view.bodyView.text, "One\nTwo")
        XCTAssertEqual(view.bodyView.selectedRange, NSRange(location: 4, length: 0))
        XCTAssertTrue(backspace(at: 4, in: view))
    }

    func testTheCaretNeverStopsInsideAMarker() {
        let view = canvas("One\n- [ ] Two")
        view.bodyView.selectedRange = NSRange(location: 6, length: 0)
        view.textViewDidChangeSelection(view.bodyView)
        XCTAssertEqual(view.bodyView.selectedRange.location, 10)
        view.bodyView.selectedRange = NSRange(location: 9, length: 0)
        view.textViewDidChangeSelection(view.bodyView)
        XCTAssertEqual(view.bodyView.selectedRange.location, 3)
    }

    func testReturnInAListStartsTheNextItem() {
        let view = canvas("- [x] One")
        XCTAssertFalse(view.textView(
            view.bodyView,
            shouldChangeTextIn: NSRange(location: 9, length: 0),
            replacementText: "\n"
        ))
        XCTAssertEqual(view.bodyView.text, "- [x] One\n- [ ] ")
        XCTAssertEqual(view.bodyView.selectedRange.location, 16)
    }

    func testTheTitleStaysOneLine() {
        let view = canvas("", title: "")
        XCTAssertFalse(view.textView(
            view.titleView,
            shouldChangeTextIn: NSRange(location: 0, length: 0),
            replacementText: "Two\nlines"
        ))
        XCTAssertEqual(view.titleView.text, "Two lines")
    }

    func testEachBoxIsAnActionForVoiceOver() {
        let view = canvas("Plan\n- [ ] Two\n- [x] Three")
        let actions = view.bodyView.accessibilityCustomActions ?? []
        XCTAssertEqual(actions.map(\.name), ["Two", "Three"])
        _ = actions.last?.actionHandler?(actions[1])
        guard case .toggleTask(let line)? = sent.last else { return XCTFail("nothing sent") }
        XCTAssertEqual(line, 2)
    }

    /// The keystroke path restyles one paragraph, however long the note.
    func testTypingInALongNoteStaysUnderAFrame() {
        let long = (0..<1_000).map { "- [ ] Item **\($0)** with a few words" }.joined(separator: "\n")
        let view = canvas(long)
        view.bodyView.layoutManager.ensureLayout(for: view.bodyView.textContainer)
        let styling = NoteCanvasStyling(theme: .preview, traits: .current)
        let storage = view.bodyView.textStorage
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for step in 0..<100 {
                styling.apply(to: storage, range: NSRange(location: step * 30, length: 0), active: nil)
            }
        }
        XCTAssertLessThan(elapsed / 100, .milliseconds(8))
    }
}
#endif
