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
        var scanner = Scanner(chars: Array(source))
        scanner.run()
        return Rendered(markdown: scanner.out, remoteAddresses: scanner.remote)
    }

    private struct Scanner {
        let chars: [Character]
        var out = ""
        var remote: [String] = []
        var index = 0

        mutating func run() {
            while index < chars.count {
                let atLineStart = index == 0 || chars[index - 1].isNewline
                if atLineStart, copyFencedBlock() {
                    continue
                }
                switch chars[index] {
                case "\\":
                    copy(to: min(index + 2, chars.count))
                case "`":
                    copyCodeSpan()
                case "!":
                    if !rewriteEmbed(), !rewriteImage() {
                        copy(to: index + 1)
                    }
                case "<":
                    if !rewriteTag() {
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

        /// The fence that opens on the line at `start`, if one does. A fence
        /// may sit inside a list item or a quote, so the indent and any ">"
        /// are stepped over.
        private func fence(at start: Int) -> (mark: Character, length: Int, end: Int)? {
            var at = start
            while at < chars.count, chars[at] == " " || chars[at] == "\t" || chars[at] == ">" {
                at += 1
            }
            guard at < chars.count, chars[at] == "`" || chars[at] == "~" else { return nil }
            let mark = chars[at]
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

        /// Copies a fenced code block as it is, to its closing fence or the
        /// end of the note.
        private mutating func copyFencedBlock() -> Bool {
            guard let opening = fence(at: index) else { return false }
            let firstLineEnd = lineEnd(from: opening.end)
            // "```x```" on one line is a code span, not a fence.
            if opening.mark == "`", chars[opening.end ..< firstLineEnd].contains("`") {
                return false
            }
            var at = firstLineEnd
            while at < chars.count {
                let next = lineEnd(from: at)
                if let closing = fence(at: at), closing.mark == opening.mark, closing.length >= opening.length,
                   chars[closing.end ..< next].allSatisfy(\.isWhitespace)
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
            guard char(index + 1) == "[" else { return false }
            // The text, to its closing bracket.
            var at = index + 2
            var depth = 0
            var alt = ""
            while let next = char(at) {
                if next == "\\", let escaped = char(at + 1), !escaped.isNewline {
                    alt.append(escaped)
                    at += 2
                    continue
                }
                if next.isNewline, isBlankLine(after: at) {
                    return false
                }
                if next == "]" {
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
            guard char(at) == "]", char(at + 1) == "(" else { return false }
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
