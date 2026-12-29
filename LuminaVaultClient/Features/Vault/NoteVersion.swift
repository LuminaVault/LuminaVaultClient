// LuminaVaultClient/LuminaVaultClient/Features/Vault/NoteVersion.swift
// Backlog E5.4: conflict-safe note saves. The reader remembers the sha256 of
// the bytes it loaded and sends it as `If-Match`; the server answers 412 when
// another device saved in between, instead of silently overwriting it.
import CryptoKit
import Foundation

enum NoteVersion {
    /// Lowercase hex sha256, the form the server stores and compares.
    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The `If-Match` value for a loaded version (a quoted entity tag).
    static func ifMatch(_ sha: String?) -> String? {
        sha.map { "\"\($0)\"" }
    }

    /// True for the server's "the note changed since you opened it" answer.
    static func isConflict(_ error: Error) -> Bool {
        if case let APIError.httpError(statusCode, _) = error { return statusCode == 412 }
        return false
    }
}

/// The text of a note together with the version it was read at. The two are
/// one value so an editor can never hold text without the version a save has
/// to be checked against.
struct NoteText: Equatable {
    let text: String
    let sha: String

    /// Nil when the bytes are not UTF-8: showing them as an empty note would
    /// let a save replace the file with nothing.
    init?(data: Data) {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        self.text = text
        sha = NoteVersion.sha256(data)
    }
}
