import Foundation

/// Vault file names the server accepts.
///
/// The server's `SanitizePath` (server Go #196) allows letters, marks,
/// numbers, `.`, `_`, `-` and U+0020 in a path segment, but no space at either
/// end of one, and stores names in Unicode NFC. Anything else is a 400
/// `path contains illegal characters`. iOS hands out file names that break
/// those rules all the time: NFD from the file system, `report (1).pdf`,
/// `Tom's & Jerry's`, U+202F from a screenshot's time stamp.
nonisolated enum VaultName {
    /// A name cut down to its first 120 characters before the extension,
    /// well inside the server's 512-character path limit.
    static let maxStemLength = 120

    /// One file name the server accepts, made from `raw`: NFC, every other
    /// whitespace as U+0020, each run of refused characters as one `-`, and
    /// no space, `-` or `.` at either end of the name before the extension.
    /// The extension is kept. `fallback` names a file whose name has nothing
    /// left. A `/` is refused like any other character: this names a file,
    /// it does not build a path.
    static func clean(_ raw: String, fallback: String = "file") -> String {
        let (stem, ext) = parts(raw, fallback: fallback)
        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }

    /// `clean(_:)` before it is joined: the name without its extension, and
    /// the extension (empty when there is none). For a caller that adds a
    /// suffix or a default extension of its own.
    static func parts(_ raw: String, fallback: String = "file") -> (stem: String, ext: String) {
        let name = raw.precomposedStringWithCanonicalMapping
        var stemPart = name
        var ext = ""
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            let candidate = name[name.index(after: dot)...]
            if !candidate.isEmpty, candidate.unicodeScalars.allSatisfy(isASCIIAlphanumeric) {
                ext = String(candidate)
                stemPart = String(name[..<dot])
            }
        }
        var stem = trimEnds(cleanSegment(stemPart))
        stem = trimEnds(String(stem.prefix(maxStemLength)))
        if stem.isEmpty {
            stem = fallback
        }
        return (stem, ext)
    }

    /// A path typed by hand, with each segment trimmed of the whitespace
    /// around it and empty segments dropped: ` notes / My Note.md ` becomes
    /// `notes/My Note.md`. Nothing else changes, so a character the server
    /// refuses still gets the server's own error.
    static func trimSegments(_ raw: String) -> String {
        raw.split(separator: "/", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
    }

    /// True for a character `SanitizePath` takes inside a segment.
    static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == " " || scalar == "." || scalar == "_" || scalar == "-" {
            return true
        }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    private static func cleanSegment(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        var lastWasDash = false
        for scalar in raw.unicodeScalars {
            let mapped: Unicode.Scalar = scalar.properties.isWhitespace ? " " : scalar
            if isAllowed(mapped) {
                out.append(mapped)
                lastWasDash = mapped == "-"
            } else if !lastWasDash {
                out.append("-")
                lastWasDash = true
            }
        }
        return String(out)
    }

    private static func trimEnds(_ raw: String) -> String {
        let edge: (Character) -> Bool = { $0 == " " || $0 == "-" || $0 == "." }
        var out = Substring(raw).drop(while: edge)
        while let last = out.last, edge(last) {
            out.removeLast()
        }
        return String(out)
    }

    private static func isASCIIAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII && (scalar.properties.isAlphabetic || scalar.properties.numericType != nil)
    }
}
