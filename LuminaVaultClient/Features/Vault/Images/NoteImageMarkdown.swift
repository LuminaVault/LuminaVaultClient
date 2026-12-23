// A note's markdown, with its images rewritten for the reader.
//
// Image forms read: `![alt](path)`, `![alt|300](path)`, `<img src>`, and
// Obsidian's `![[photo.png]]` / `![[photo.png|300]]`. Each becomes a standard
// markdown image whose address is a `NoteImageLink` URL. An embed of anything
// else (`![[Another note]]`) stays as text, and so does everything inside a
// code block or a code span.
//
// This is a convenience, not the guard. What may load is decided where the
// image is drawn (`NoteImageStore`), because the markdown parser has the last
// word on what an image is: a reference-style image is not rewritten here and
// still loads nothing it should not.

import Foundation

nonisolated enum NoteImageMarkdown {
    struct Rendered: Equatable {
        var markdown: String
        /// The images on other sites, in the order written. The reader is
        /// asked about these before any is loaded.
        var remoteAddresses: [String]
    }

    static func render(_ source: String) -> Rendered {
        measured(source).rendered
    }

    /// `render`, with the number of characters that were read ahead for
    /// nothing. The tests hold that number to the length of the note.
    static func measured(_ source: String) -> (rendered: Rendered, wasted: Int) {
        var scanner = Scanner(chars: Array(source))
        scanner.run()
        return (Rendered(markdown: scanner.out, remoteAddresses: scanner.remote), scanner.wasted)
    }

    /// How far the rewrite may read ahead for nothing, in all, for a note of
    /// `count` characters. Text made of openings that never close ("![a](" a
    /// thousand times) would otherwise be read again from every opening.
    static func budget(for count: Int) -> Int {
        64 * count + 65536
    }

    private struct Scanner {
        let chars: [Character]
        var out = ""
        var remote: [String] = []
        var index = 0
        /// Characters read ahead by attempts that rewrote nothing.
        var wasted = 0
        /// How far the last attempt read.
        private var cursor = 0
        /// No "]" lies between here and the position before it: an image
        /// that opens in that stretch has no end, and is not looked for.
        private var noBracketBefore = 0
        /// The list items the line being read sits in, outermost first.
        private var lists: [ListItem] = []

        init(chars: [Character]) {
            self.chars = chars
        }

        mutating func run() {
            let budget = NoteImageMarkdown.budget(for: chars.count)
            while index < chars.count {
                if wasted > budget {
                    // Past any real note. The rest is left as written: what
                    // may load is decided where an image is drawn, not here.
                    copy(to: chars.count)
                    break
                }
                let atLineStart = index == 0 || chars[index - 1].isNewline
                if atLineStart, copyFencedBlock() {
                    continue
                }
                cursor = index
                switch chars[index] {
                case "\\":
                    copy(to: min(index + 2, chars.count))
                case "`":
                    copyCodeSpan()
                case "!":
                    if !rewriteEmbed(), !rewriteImage() {
                        wasted += cursor - index
                        copy(to: index + 1)
                    }
                case "<":
                    if !rewriteTag() {
                        wasted += cursor - index
                        copy(to: index + 1)
                    }
                default:
                    copy(to: index + 1)
                }
            }
        }

        private mutating func copy(to end: Int) {
            out.append(contentsOf: chars[index ..< end])
            index = end
        }

        // MARK: Code

        /// A list item: the quote marks before it, and the column where its
        /// text starts, counted after them.
        private struct ListItem {
            var quotes: Int
            var content: Int
        }

        /// How a line begins: its quote marks, its indent, a list marker.
        private struct LineStart {
            /// The ">" marks.
            var quotes = 0
            /// Columns of white space after the last ">".
            var indent = 0
            /// The first character that is none of those.
            var content = 0
            /// The width of a list marker at `content`, with its space.
            var marker: Int?
            var isBlank = false
        }

        /// No more than `quotes` quote marks are read: past those a ">" is text.
        private func lineStart(at start: Int, quotes: Int = .max) -> LineStart {
            var line = LineStart()
            var at = start
            while let next = char(at) {
                if next == " " {
                    line.indent += 1
                } else if next == "\t" {
                    line.indent += 4
                } else if next == ">", line.indent < 4, line.quotes < quotes {
                    line.quotes += 1
                    line.indent = 0
                    if char(at + 1) == " " {
                        at += 1
                    }
                } else {
                    break
                }
                at += 1
            }
            line.content = at
            guard let first = char(at), !first.isNewline else {
                line.isBlank = true
                return line
            }
            var end = at
            if "-*+".contains(first) {
                end += 1
            } else {
                while let digit = char(end), digit.isASCII, digit.isNumber, end - at < 9 {
                    end += 1
                }
                guard end > at, let stop = char(end), stop == "." || stop == ")" else { return line }
                end += 1
            }
            if let space = char(end), space == " " || space == "\t" {
                line.marker = end - at + 1
            }
            return line
        }

        /// The run of three or more "`" or "~" at `at`.
        private func fenceRun(at: Int) -> (mark: Character, length: Int, end: Int)? {
            guard let mark = char(at), mark == "`" || mark == "~" else { return nil }
            var end = at
            while end < chars.count, chars[end] == mark {
                end += 1
            }
            return end - at >= 3 ? (mark, end - at, end) : nil
        }

        private func lineEnd(from start: Int) -> Int {
            var at = start
            while at < chars.count, !chars[at].isNewline {
                at += 1
            }
            return min(at + 1, chars.count)
        }

        /// Copies a fenced code block as it is. It ends at its closing fence,
        /// or where the quote or the list item it sits in ends, or with the
        /// note. A fence four or more columns in is not one, unless a list
        /// item put it there.
        private mutating func copyFencedBlock() -> Bool {
            let line = lineStart(at: index)
            var fenceAt = line.content
            var indent = line.indent
            if !line.isBlank {
                lists.removeAll {
                    $0.quotes > line.quotes || ($0.quotes == line.quotes && $0.content > line.indent)
                }
            }
            if let marker = line.marker {
                // "- ```": the fence is the first thing in the item.
                lists.append(ListItem(quotes: line.quotes, content: line.indent + marker))
                indent = line.indent + marker
                fenceAt = line.content + marker
                while let next = char(fenceAt), next == " " || next == "\t" {
                    fenceAt += 1
                }
            }
            // Columns are counted after the quote marks, so only an item at
            // the same depth says anything about this line.
            let item = lists.last { $0.quotes == line.quotes }?.content
            guard indent - (item ?? 0) < 4, let opening = fenceRun(at: fenceAt) else { return false }
            let firstLineEnd = lineEnd(from: opening.end)
            // "```x```" on one line is a code span, not a fence.
            if opening.mark == "`", chars[opening.end ..< firstLineEnd].contains("`") {
                return false
            }
            var at = firstLineEnd
            while at < chars.count {
                let inner = lineStart(at: at, quotes: line.quotes)
                if inner.quotes < line.quotes {
                    break
                }
                if let item, item > 0, !inner.isBlank, inner.indent < item {
                    break
                }
                let next = lineEnd(from: at)
                // Four columns in it is code, and the block goes on.
                if inner.indent - (item ?? 0) < 4,
                   let closing = fenceRun(at: inner.content), closing.mark == opening.mark,
                   closing.length >= opening.length, chars[closing.end ..< next].allSatisfy(\.isWhitespace)
                {
                    at = next
                    break
                }
                at = next
            }
            copy(to: at)
            return true
        }

        /// Copies a code span as it is. A run of backticks with no partner in
        /// the same paragraph is just backticks.
        private mutating func copyCodeSpan() {
            var runEnd = index
            while runEnd < chars.count, chars[runEnd] == "`" {
                runEnd += 1
            }
            let length = runEnd - index
            var at = runEnd
            while at < chars.count {
                if chars[at] == "`" {
                    var end = at
                    while end < chars.count, chars[end] == "`" {
                        end += 1
                    }
                    if end - at == length {
                        copy(to: end)
                        return
                    }
                    at = end
                } else if chars[at].isNewline, isBlankLine(after: at) {
                    break
                } else {
                    at += 1
                }
            }
            wasted += at - index
            copy(to: runEnd)
        }

        private func isBlankLine(after newline: Int) -> Bool {
            var at = newline + 1
            while at < chars.count, chars[at] == " " || chars[at] == "\t" {
                at += 1
            }
            return at >= chars.count || chars[at].isNewline
        }

        // MARK: Images

        private func char(_ at: Int) -> Character? {
            at < chars.count ? chars[at] : nil
        }

        /// `![[photo.png]]`, `![[folder/photo.png|300]]`, `![[photo.png#x|text]]`.
        private mutating func rewriteEmbed() -> Bool {
            guard char(index + 1) == "[", char(index + 2) == "[" else { return false }
            var at = index + 3
            defer { cursor = max(cursor, at) }
            var target = ""
            while let next = char(at), !"]|#".contains(next), !next.isNewline {
                target.append(next)
                at += 1
            }
            if char(at) == "#" {
                while let next = char(at), !"]|".contains(next), !next.isNewline {
                    at += 1
                }
            }
            var label = ""
            if char(at) == "|" {
                at += 1
                while let next = char(at), next != "]", !next.isNewline {
                    label.append(next)
                    at += 1
                }
            }
            guard char(at) == "]", char(at + 1) == "]" else { return false }
            target = target.trimmingCharacters(in: .whitespaces)
            guard NoteImagePaths.isImagePath(target) else { return false }
            let link = NoteImageLink.embed(target: target, label: label.trimmingCharacters(in: .whitespaces))
            emit(link, replacing: at + 2)
            return true
        }

        /// `![alt](path)`, `![alt](<path with spaces> "title")`.
        private mutating func rewriteImage() -> Bool {
            guard char(index + 1) == "[", index >= noBracketBefore else { return false }
            // The text, to its closing bracket.
            var at = index + 2
            defer { cursor = max(cursor, at) }
            var depth = 0
            var alt = ""
            var sawBracket = false
            while let next = char(at) {
                if next == "\\", let escaped = char(at + 1), !escaped.isNewline {
                    sawBracket = sawBracket || escaped == "]"
                    alt.append(escaped)
                    at += 2
                    continue
                }
                if next.isNewline, isBlankLine(after: at) {
                    break
                }
                if next == "]" {
                    sawBracket = true
                    if depth == 0 {
                        break
                    }
                    depth -= 1
                } else if next == "[" {
                    depth += 1
                }
                alt.append(next)
                at += 1
            }
            guard char(at) == "]" else {
                if !sawBracket {
                    noBracketBefore = at
                }
                return false
            }
            guard char(at + 1) == "(" else { return false }
            at += 2
            skipWhitespace(&at)

            // The address.
            var src = ""
            if char(at) == "<" {
                at += 1
                while let next = char(at), next != ">" {
                    if next == "<" || next.isNewline {
                        return false
                    }
                    src.append(next)
                    at += 1
                }
                guard char(at) == ">" else { return false }
                at += 1
            } else {
                var parens = 0
                while let next = char(at), !next.isWhitespace {
                    if next == "\\", let escaped = char(at + 1), Self.isPunctuation(escaped) {
                        src.append(escaped)
                        at += 2
                        continue
                    }
                    if next == "(" {
                        parens += 1
                    } else if next == ")" {
                        if parens == 0 {
                            break
                        }
                        parens -= 1
                    }
                    src.append(next)
                    at += 1
                }
                guard !src.isEmpty else { return false }
            }
            skipWhitespace(&at)

            // A title, which is not shown.
            if let opener = char(at), "\"'(".contains(opener) {
                let closer: Character = opener == "(" ? ")" : opener
                at += 1
                while let next = char(at), next != closer {
                    if next.isNewline, isBlankLine(after: at) {
                        return false
                    }
                    at += next == "\\" ? 2 : 1
                }
                guard char(at) == closer else { return false }
                at += 1
                skipWhitespace(&at)
            }
            guard char(at) == ")" else { return false }

            emit(NoteImageLink.classify(src: src, alt: alt), replacing: at + 1)
            return true
        }

        /// `<img src="photo.png" alt="A photo" width="300">`.
        private mutating func rewriteTag() -> Bool {
            let name = chars[min(index + 1, chars.count) ..< min(index + 4, chars.count)]
            guard String(name).lowercased() == "img", let after = char(index + 4),
                  after.isWhitespace || after == "/" || after == ">"
            else { return false }
            var at = index + 4
            defer { cursor = max(cursor, at) }
            while let next = char(at), next != ">" {
                if next == "<" || (next.isNewline && isBlankLine(after: at)) {
                    return false
                }
                at += 1
            }
            guard char(at) == ">" else { return false }
            let attributes = Self.attributes(in: String(chars[index + 4 ..< at]))
            guard let src = attributes["src"] else { return false }
            let link = NoteImageLink.classify(
                src: src,
                alt: attributes["alt"] ?? "",
                width: attributes["width"].flatMap { Int($0) },
            )
            emit(link, replacing: at + 1)
            return true
        }

        private func skipWhitespace(_ at: inout Int) {
            while let next = char(at), next.isWhitespace, !(next.isNewline && isBlankLine(after: at)) {
                at += 1
            }
        }

        /// Writes `link` in place of the text up to `end`.
        private mutating func emit(_ link: NoteImageLink, replacing end: Int) {
            switch link.source {
            case .embedded:
                copy(to: end)
                return
            case .unreadable:
                out.append(Self.escaped(link.alt))
            case .vault, .remote:
                guard let url = link.url else {
                    copy(to: end)
                    return
                }
                if case let .remote(address) = link.source {
                    remote.append(address)
                }
                // In angle brackets: a bracket in the address ends nothing.
                out.append("![\(Self.escaped(link.alt))](<\(url.absoluteString)>)")
            }
            index = end
        }

        // MARK: Text

        private static func isPunctuation(_ char: Character) -> Bool {
            char.isASCII && (char.isPunctuation || char.isSymbol)
        }

        /// `text` as markdown that reads as plain text on one line.
        private static func escaped(_ text: String) -> String {
            var out = ""
            for char in text {
                if char.isNewline {
                    out.append(" ")
                } else {
                    if isPunctuation(char) {
                        out.append("\\")
                    }
                    out.append(char)
                }
            }
            return out
        }

        /// The attributes of an HTML tag, names in lower case.
        private static func attributes(in tag: String) -> [String: String] {
            let pattern = #"([A-Za-z][\w-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return [:] }
            let text = tag as NSString
            var found: [String: String] = [:]
            for match in regex.matches(in: tag, range: NSRange(location: 0, length: text.length)) {
                let name = text.substring(with: match.range(at: 1)).lowercased()
                for group in 2 ... 4 where match.range(at: group).location != NSNotFound {
                    let value = text.substring(with: match.range(at: group))
                    if found[name] == nil {
                        found[name] = unescaped(value)
                    }
                }
            }
            return found
        }

        private static func unescaped(_ html: String) -> String {
            html.replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#39;", with: "'")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&amp;", with: "&")
        }
    }
}
