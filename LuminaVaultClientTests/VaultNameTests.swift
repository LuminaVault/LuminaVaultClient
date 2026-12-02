import Foundation
import XCTest
@testable import LuminaVaultClient

/// Vault names and paths against the server's rules since server Go #196:
/// letters, marks, numbers, `.`, `_`, `-` and inner U+0020 in a segment,
/// names stored in NFC, and a files catch-all decoded once per segment.
final class VaultNameTests: XCTestCase {
    // MARK: - VaultName.clean

    func testCleanKeepsANameTheServerAccepts() {
        XCTAssertEqual(VaultName.clean("My Note.md"), "My Note.md")
        XCTAssertEqual(VaultName.clean("Lore_v0.1-final.pdf"), "Lore_v0.1-final.pdf")
        XCTAssertEqual(VaultName.clean("日本.md"), "日本.md")
        XCTAssertEqual(VaultName.clean("Two  spaces.md"), "Two  spaces.md")
    }

    func testCleanNormalisesToNFC() {
        let nfd = "cafe\u{301}.pdf"
        let cleaned = VaultName.clean(nfd)
        XCTAssertEqual(cleaned, "caf\u{E9}.pdf")
        XCTAssertEqual(Array(cleaned.unicodeScalars), Array("caf\u{E9}.pdf".unicodeScalars))
    }

    func testCleanMapsOtherWhitespaceToASpace() {
        // U+202F is what a screenshot's time stamp puts before "PM".
        XCTAssertEqual(VaultName.clean("Shot 9.41\u{202F}PM.png"), "Shot 9.41 PM.png")
        XCTAssertEqual(VaultName.clean("a\u{00A0}b\tc\u{3000}d.md"), "a b c d.md")
    }

    func testCleanReplacesRefusedCharactersWithADash() {
        XCTAssertEqual(VaultName.clean("report (1).pdf"), "report -1.pdf")
        XCTAssertEqual(VaultName.clean("Tom's & Jerry's.md"), "Tom-s - Jerry-s.md")
        XCTAssertEqual(VaultName.clean("a?b#c%d.md"), "a-b-c-d.md")
        XCTAssertEqual(VaultName.clean("a/b.md"), "a-b.md")
        XCTAssertEqual(VaultName.clean("x-(y).md"), "x-y.md")
    }

    func testCleanTrimsTheEndsOfTheName() {
        XCTAssertEqual(VaultName.clean("  padded  .md"), "padded.md")
        XCTAssertEqual(VaultName.clean("\u{202F}Note\u{202F}.md"), "Note.md")
        XCTAssertEqual(VaultName.clean(".hidden.md"), "hidden.md")
        XCTAssertEqual(VaultName.clean("(draft).md"), "draft.md")
    }

    func testCleanKeepsTheExtension() {
        XCTAssertEqual(VaultName.clean("Scan.PDF"), "Scan.PDF")
        XCTAssertEqual(VaultName.clean("no extension"), "no extension")
        XCTAssertEqual(VaultName.clean("archive.tar.gz"), "archive.tar.gz")
    }

    func testCleanFallsBackWhenNothingIsLeft() {
        XCTAssertEqual(VaultName.clean("🚀.png"), "file.png")
        XCTAssertEqual(VaultName.clean("   "), "file")
        XCTAssertEqual(VaultName.clean("(?).md", fallback: "note"), "note.md")
    }

    func testCleanCapsTheStem() {
        let long = String(repeating: "a", count: 300) + ".md"
        let cleaned = VaultName.clean(long)
        XCTAssertEqual(cleaned, String(repeating: "a", count: VaultName.maxStemLength) + ".md")
        // A cut that lands on a space is trimmed, not left at the end.
        let spaced = String(repeating: "b", count: VaultName.maxStemLength - 1) + " cd.md"
        XCTAssertEqual(VaultName.clean(spaced), String(repeating: "b", count: VaultName.maxStemLength - 1) + ".md")
    }

    func testCleanOutputPassesTheServerRule() {
        let inputs = [
            "cafe\u{301} (1).pdf", "Tom's & Jerry's.md", " lead.md", "trail .md",
            "9.41\u{202F}PM.png", "🚀🚀.md", "a\u{200B}b.md", "日本 語.md",
        ]
        for input in inputs {
            let cleaned = VaultName.clean(input)
            XCTAssertTrue(cleaned.unicodeScalars.allSatisfy(VaultName.isAllowed), "\(input) -> \(cleaned)")
            XCTAssertFalse(cleaned.hasPrefix(" ") || cleaned.hasSuffix(" "), "\(input) -> \(cleaned)")
            XCTAssertEqual(
                Array(cleaned.unicodeScalars),
                Array(cleaned.precomposedStringWithCanonicalMapping.unicodeScalars),
                input,
            )
        }
    }

    // MARK: - VaultName.trimSegments

    func testTrimSegmentsTrimsEachSegment() {
        XCTAssertEqual(VaultName.trimSegments(" notes / My Note.md "), "notes/My Note.md")
        XCTAssertEqual(VaultName.trimSegments("a /\u{00A0}b.md"), "a/b.md")
        XCTAssertEqual(VaultName.trimSegments("/notes//x.md"), "notes/x.md")
        XCTAssertEqual(VaultName.trimSegments("keeps (this).md"), "keeps (this).md")
        XCTAssertEqual(VaultName.trimSegments("  "), "")
    }

    // MARK: - Encoded file URLs

    /// The exact URL the files catch-all receives, through the same
    /// `URL(string:relativeTo:)` that `BaseHTTPClient` uses.
    func testFilesPathEncodingTable() throws {
        let base = try XCTUnwrap(URL(string: "https://api.example.com"))
        let table: [(path: String, url: String)] = [
            ("inbox/My Note.md", "https://api.example.com/v1/vault/files/inbox/My%20Note.md"),
            ("inbox/what?.md", "https://api.example.com/v1/vault/files/inbox/what%3F.md"),
            ("inbox/a#b.md", "https://api.example.com/v1/vault/files/inbox/a%23b.md"),
            ("inbox/100%.md", "https://api.example.com/v1/vault/files/inbox/100%25.md"),
            // NFD is sent as given: a file stored as NFD is found by its bytes.
            ("inbox/cafe\u{301}.md", "https://api.example.com/v1/vault/files/inbox/cafe%CC%81.md"),
            ("inbox/caf\u{E9}.md", "https://api.example.com/v1/vault/files/inbox/caf%C3%A9.md"),
            ("inbox/../secret.md", "https://api.example.com/v1/vault/files/inbox/%2E%2E/secret.md"),
            ("inbox/./x.md", "https://api.example.com/v1/vault/files/inbox/%2E/x.md"),
            ("日本/日本.md", "https://api.example.com/v1/vault/files/%E6%97%A5%E6%9C%AC/%E6%97%A5%E6%9C%AC.md"),
        ]
        for row in table {
            let path = VaultEndpoints.DeleteFile(relativePath: row.path).path
            let url = try XCTUnwrap(URL(string: path, relativeTo: base), row.path)
            XCTAssertEqual(url.absoluteString, row.url, row.path)
        }
    }

    func testDotSegmentsAreNotResolvedAway() throws {
        let base = try XCTUnwrap(URL(string: "https://api.example.com"))
        let path = VaultEndpoints.DeleteFile(relativePath: "a/../b.md").path
        let url = try XCTUnwrap(URL(string: path, relativeTo: base))
        XCTAssertEqual(url.standardized.path(percentEncoded: true), "/v1/vault/files/a/%2E%2E/b.md")
    }

    // MARK: - Slug fallbacks

    func testInsightSavePathFallsBackWhenTheHeadlineHasNoLetters() {
        XCTAssertEqual(InsightDetailViewModel.savePath(headline: "Sleep & Focus!"), "insights/sleep-focus.md")
        XCTAssertEqual(InsightDetailViewModel.savePath(headline: ""), "insights/insight.md")
        XCTAssertEqual(InsightDetailViewModel.savePath(headline: "?!"), "insights/insight.md")
        XCTAssertEqual(InsightDetailViewModel.savePath(headline: "🚀"), "insights/insight.md")
    }
}
