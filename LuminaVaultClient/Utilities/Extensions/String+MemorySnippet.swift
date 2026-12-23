import Foundation

nonisolated extension String {
    /// A memory snippet as prose. The server cuts it from the note's source on
    /// one line, so it arrives with Markdown marks in it: `# Title Text ##
    /// Related - [[other-note]]`. This drops the marks and keeps the words. A
    /// link the server cut in half loses its brackets too.
    var plainMemorySnippet: String {
        var text = self
        for (pattern, replacement) in Self.snippetMarks {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// In order: note links with a label, other note links, a note link cut off
    /// at the end, web links, headings, bold and code marks.
    private static let snippetMarks: [(String, String)] = [
        (#"!?\[\[[^\[\]|]*\|([^\[\]]*)\]\]"#, "$1"),
        (#"!?\[\[([^\[\]]*)\]\]"#, "$1"),
        (#"!?\[\[(?:[^\[\]|]*\|)?([^\[\]]*)$"#, "$1"),
        (#"!?\[([^\[\]]*)\]\([^()\s]*\)"#, "$1"),
        (#"(^|\s)#{1,6}\s+"#, "$1"),
        (#"\*\*|`"#, ""),
    ]
}
