import XCTest
@testable import LuminaVaultClient

final class NoteTextTests: XCTestCase {
    func testKeepsTheTextWithTheVersionOfItsBytes() throws {
        let data = Data("# Café\r\n".utf8)
        let note = try XCTUnwrap(NoteText(data: data))
        XCTAssertEqual(note.text, "# Café\r\n")
        XCTAssertEqual(note.sha, NoteVersion.sha256(data))
    }

    func testAnEmptyNoteIsStillANote() throws {
        let note = try XCTUnwrap(NoteText(data: Data()))
        XCTAssertEqual(note.text, "")
    }

    func testBytesThatAreNotTextAreNotAnEmptyNote() {
        XCTAssertNil(NoteText(data: Data([0xFF, 0xFE, 0x41, 0xD8])))
    }
}
