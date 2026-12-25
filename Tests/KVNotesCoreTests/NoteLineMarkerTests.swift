import Foundation
import KVNotesCore
import XCTest

final class NoteLineMarkerTests: XCTestCase {
    private func marker(_ line: String) -> NoteLineMarker? {
        NoteLineMarker.find(in: line as NSString, line: NSRange(location: 0, length: (line as NSString).length))
    }

    func testReadsEveryKindOfLine() {
        XCTAssertEqual(marker("# Title")?.kind, .heading(level: 1))
        XCTAssertEqual(marker("### Small")?.kind, .heading(level: 3))
        XCTAssertEqual(marker("- [ ] Milk")?.kind, .task(isDone: false))
        XCTAssertEqual(marker("- [x] Milk")?.kind, .task(isDone: true))
        XCTAssertEqual(marker("* Milk")?.kind, .bullet)
        XCTAssertEqual(marker("> Said")?.kind, .quote)
        for plain in ["", "   ", "#hashtag", "#### four", "-dash", "-", "- [y] no", "words - here"] {
            XCTAssertNotEqual(marker(plain)?.kind, .task(isDone: false), plain)
            if plain != "- [y] no" { XCTAssertNil(marker(plain), plain) }
        }
    }

    func testRangeSkipsIndentationAndEndsAfterTheSpace() {
        let found = marker("  - [x] Milk")
        XCTAssertEqual(found?.indentation, 2)
        XCTAssertEqual(found?.range, NSRange(location: 2, length: 6))
    }

    func testPlainTextKeepsWordsBoxesAndBullets() {
        let markdown = "## Documents\n- [x] **Passport**\n- [ ] Charger\n- one\n> quiet\n\nPlain *text*"
        XCTAssertEqual(
            NotePlainText.text(title: " Trip ", markdown: markdown),
            "Trip\n\nDocuments\n☑ Passport\n☐ Charger\n• one\nquiet\n\nPlain text"
        )
        XCTAssertEqual(NotePlainText.text(title: "", markdown: "Only"), "Only")
    }

    func testOneKeyChangesEverySelectedLine() {
        let text = "Milk\n\n  Bread\nEggs"
        let listed = MarkdownInsertion.apply(.checklist, to: text, selection: 0..<text.count)
        XCTAssertEqual(listed.text, "- [ ] Milk\n\n- [ ]   Bread\n- [ ] Eggs")
        XCTAssertEqual(listed.caretOffset, listed.text.count)
        let plain = MarkdownInsertion.apply(.checklist, to: listed.text, selection: 0..<listed.text.count)
        XCTAssertEqual(plain.text, text)
        let bullets = MarkdownInsertion.apply(.bulletList, to: listed.text, selection: 0..<listed.text.count)
        XCTAssertEqual(bullets.text, "- Milk\n\n-   Bread\n- Eggs")
    }

    func testASelectionEndingAtALineBreakLeavesTheNextLineAlone() {
        let result = MarkdownInsertion.apply(.bulletList, to: "One\nTwo", selection: 0..<4)
        XCTAssertEqual(result.text, "- One\nTwo")
    }

    func testClearingTurnsALineBackIntoPlainText() {
        let result = MarkdownInsertion.clearLineStyle(in: "One\n## Two", selection: 9..<9)
        XCTAssertEqual(result.text, "One\nTwo")
        XCTAssertEqual(result.caretOffset, 6)
        XCTAssertEqual(MarkdownInsertion.clearLineStyle(in: "One", selection: 1..<1).text, "One")
    }
}
