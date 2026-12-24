// Which vault file an image in a note means.
//
// Notes come from several places and each writes images its own way: the
// Notion import writes paths relative to the note, Obsidian writes a bare file
// name that can be in any folder, and others write a path from the vault's
// root. The rules are the web app's (`src/lib/vault/image-paths.ts` and
// `names.ts`); keep the two in step.

import Foundation
import LuminaVaultShared

/// An image as a note names it.
nonisolated struct NoteImageReference: Hashable {
    /// As written in the note, decoded.
    var target: String
    /// Written as `![[…]]`, where a bare name means "wherever it is".
    var embed: Bool
}

/// Where a note is: image paths are relative to it.
nonisolated struct NotePlace: Hashable {
    var path: String
    var spaceID: UUID?
}

nonisolated enum NoteImagePaths {
    /// The image types the server stores.
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "heic", "heif"]

    static func isImagePath(_ path: String) -> Bool {
        guard let dot = path.lastIndex(of: ".") else { return false }
        return imageExtensions.contains(path[path.index(after: dot)...].lowercased())
    }

    /// `inbox/photo.png` → `photo.png`.
    static func name(of path: String) -> String {
        let last = path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        return last.isEmpty ? path : last
    }

    /// Paths to try as they are, likeliest first.
    static func directPaths(_ reference: NoteImageReference, note: NotePlace) -> [String] {
        let target = reference.target
        if reference.embed, !target.contains("/") {
            return []
        }
        let fromRoot = normalize(target)
        if target.hasPrefix("/") {
            return fromRoot.map { [$0] } ?? []
        }
        let fromNote = normalize(folder(of: note.path) + target)
        var paths: [String] = []
        for path in reference.embed ? [fromRoot, fromNote] : [fromNote, fromRoot] {
            if let path, !paths.contains(path) {
                paths.append(path)
            }
        }
        return paths
    }

    /// The file name to look for when no path led to it, or nil when the
    /// target names no image. A name the server would refuse is looked for as
    /// it would have been stored.
    static func searchName(_ target: String) -> String? {
        let last = target.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let name = last.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard isImagePath(name), let dot = name.lastIndex(of: ".") else { return nil }
        if isVaultSegment(name) {
            return name
        }
        let stem = vaultNameStem(String(name[..<dot]))
        return stem.isEmpty ? nil : stem + name[dot...]
    }

    /// The listed file called `name`, closest to the note: its folder, then
    /// its Space, then anywhere. The search behind `files` matches part of a
    /// path, so `my-photo.png` comes back for `photo.png` and is dropped here.
    static func closestNamed(_ files: [VaultFileDTO], name: String, note: NotePlace) -> VaultFileDTO? {
        let wanted = name.lowercased()
        let named = files.filter {
            self.name(of: $0.path).precomposedStringWithCanonicalMapping.lowercased() == wanted
        }
        let noteFolder = folder(of: note.path)
        return named.first { folder(of: $0.path) == noteFolder }
            ?? named.first { $0.spaceId == note.spaceID }
            ?? named.first
    }

    /// `path` with "." and ".." worked out, or nil when it leaves the vault or
    /// names something the server refuses. A ".." must never reach a request.
    static func normalize(_ path: String) -> String? {
        var out: [String] = []
        for piece in path.precomposedStringWithCanonicalMapping.split(separator: "/") {
            let segment = String(piece)
            if segment == "." {
                continue
            }
            if segment == ".." {
                if out.isEmpty {
                    return nil
                }
                out.removeLast()
            } else if isVaultSegment(segment) {
                out.append(segment)
            } else {
                return nil
            }
        }
        guard let last = out.last, isImagePath(last) else { return nil }
        return out.joined(separator: "/")
    }

    /// `inbox/trip/note.md` → `inbox/trip/`, `note.md` → "".
    static func folder(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[...slash])
    }

    // MARK: - The server's rule for one path segment

    /// Whether `name` is a segment the server takes as it is: letters, marks
    /// and numbers of any script, ".", "_", "-" and the space, with no space
    /// at either end and at least one letter, mark or number.
    static func isVaultSegment(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix(" "), !name.hasSuffix(" ") else { return false }
        var hasWord = false
        for scalar in name.unicodeScalars {
            if isWord(scalar) {
                hasWord = true
            } else if !"._ -".unicodeScalars.contains(scalar) {
                return false
            }
        }
        return hasWord
    }

    /// A typed name made legal for the server, or "" when nothing legal is
    /// left: other characters become "-", or a space when they sat next to
    /// one, and no space, "-" or "." stays at either end.
    static func vaultNameStem(_ raw: String) -> String {
        let scalars = Array(raw.precomposedStringWithCanonicalMapping.unicodeScalars)
        var out = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            var afterSpaces = index
            while afterSpaces < scalars.count, scalars[afterSpaces].properties.isWhitespace {
                afterSpaces += 1
            }
            var afterOthers = afterSpaces
            while afterOthers < scalars.count, isOther(scalars[afterOthers]) {
                afterOthers += 1
            }
            guard afterOthers > afterSpaces else {
                out.append(scalars[index])
                index += 1
                continue
            }
            var end = afterOthers
            while end < scalars.count, scalars[end].properties.isWhitespace {
                end += 1
            }
            out.append(afterSpaces > index || end > afterOthers ? " " : "-")
            index = end
        }
        return String(out)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "-{2,}", with: "-", options: .regularExpression)
            .replacingOccurrences(of: "^[-. ]+|[-. ]+$", with: "", options: .regularExpression)
    }

    private static func isWord(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark,
             .decimalNumber, .letterNumber, .otherNumber:
            true
        default:
            false
        }
    }

    /// Neither kept as it is nor a space: what `vaultNameStem` replaces.
    private static func isOther(_ scalar: Unicode.Scalar) -> Bool {
        !isWord(scalar) && !scalar.properties.isWhitespace && !"._-".unicodeScalars.contains(scalar)
    }
}
