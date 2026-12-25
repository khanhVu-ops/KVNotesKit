import Foundation

/// A note as another app should receive it: the words, with boxes and bullets a person can read
/// and none of the Markdown they were written with.
public enum NotePlainText {
    public static func text(title: String, markdown: String) -> String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = body(markdown).trimmingCharacters(in: .whitespacesAndNewlines)
        return [title, body].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    public static func body(_ markdown: String) -> String {
        markdown.components(separatedBy: "\n").map(line).joined(separator: "\n")
    }

    private static func line(_ line: String) -> String {
        let text = line as NSString
        let whole = NSRange(location: 0, length: text.length)
        guard let marker = NoteLineMarker.find(in: text, line: whole) else { return withoutInlineMarkers(line) }
        let indentation = text.substring(to: marker.indentation)
        let content = withoutInlineMarkers(text.substring(from: NSMaxRange(marker.range)))
        return switch marker.kind {
        case .heading, .quote: content
        case .task(let isDone): indentation + (isDone ? "☑ " : "☐ ") + content
        case .bullet: indentation + "• " + content
        }
    }

    private static func withoutInlineMarkers(_ line: String) -> String {
        let text = line as NSString
        let result = NSMutableString(string: line)
        let whole = NSRange(location: 0, length: text.length)
        for span in NoteSyntaxHighlighting.spans(in: text, range: whole).reversed() where span.kind == .syntax {
            result.deleteCharacters(in: span.range)
        }
        return result as String
    }
}
