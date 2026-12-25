import Foundation

/// The Markdown at the start of a line that says what kind of line it is.
///
/// The one answer to "is this a heading, a task, a bullet or a quote" for everything that works on
/// the note's own text: highlighting, the canvas that draws a box where `- [ ]` is written, and
/// the keys that turn one kind of line into another.
public struct NoteLineMarker: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case heading(level: Int)
        case task(isDone: Bool)
        case bullet
        case quote
    }

    public let kind: Kind
    /// UTF-16, in the whole text: from the first marker character through the space that ends it.
    public let range: NSRange
    /// Spaces and tabs in front of the marker.
    public let indentation: Int

    public init(kind: Kind, range: NSRange, indentation: Int) {
        self.kind = kind
        self.range = range
        self.indentation = indentation
    }

    /// Reads the marker of the line at `line`, a range that starts where the line starts.
    public static func find(in text: NSString, line: NSRange) -> NoteLineMarker? {
        let end = NSMaxRange(line)
        var start = line.location
        while start < end, isSpace(text.character(at: start)) { start += 1 }
        guard start < end else { return nil }

        func marker(_ kind: Kind, length: Int) -> NoteLineMarker {
            NoteLineMarker(
                kind: kind,
                range: NSRange(location: start, length: length),
                indentation: start - line.location
            )
        }

        if let level = headingLevel(of: text, from: start, to: end) {
            return marker(.heading(level: level), length: level + 1)
        }
        guard start + 1 < end, isSpace(text.character(at: start + 1)) else { return nil }
        switch text.character(at: start) {
        case 0x3E: // >
            return marker(.quote, length: 2)
        case 0x2D, 0x2A, 0x2B: // - * +
            if let task = taskMarker(in: text, from: start, to: end) {
                return marker(.task(isDone: task.isDone), length: task.length)
            }
            return marker(.bullet, length: 2)
        default:
            return nil
        }
    }

    private static func headingLevel(of text: NSString, from start: Int, to end: Int) -> Int? {
        var index = start
        while index < end, text.character(at: index) == 0x23 { index += 1 } // #
        let hashes = index - start
        guard (1...3).contains(hashes), index < end, isSpace(text.character(at: index)) else { return nil }
        return hashes
    }

    private static func taskMarker(in text: NSString, from start: Int, to end: Int) -> (isDone: Bool, length: Int)? {
        var index = start + 1
        while index < end, isSpace(text.character(at: index)) { index += 1 }
        guard index + 3 < end, text.character(at: index) == 0x5B else { return nil } // [
        let box = text.character(at: index + 1)
        guard box == 0x20 || box == 0x78 || box == 0x58, // space, x, X
              text.character(at: index + 2) == 0x5D, // ]
              isSpace(text.character(at: index + 3))
        else { return nil }
        return (box != 0x20, index + 4 - start)
    }

    private static func isSpace(_ character: unichar) -> Bool {
        character == 0x20 || character == 0x09
    }
}
