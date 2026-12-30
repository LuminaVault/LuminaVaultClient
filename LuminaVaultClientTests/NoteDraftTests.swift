import LuminaVaultShared
import XCTest
@testable import LuminaVaultClient

final class NoteDraftTests: XCTestCase {
    private let due = Date(timeIntervalSince1970: 1_800_000_000)

    private func note(_ text: String = "body") throws -> NoteText {
        try XCTUnwrap(NoteText(data: Data(text.utf8)))
    }

    func testStartsFromTheNoteWithNothingToLose() throws {
        let saved = VaultNoteMetadataDTO(title: "Trip", tags: ["japan", "2027"], isTodo: true, done: false, dueAt: due)
        let draft = try NoteDraft(note: note(), metadata: saved)

        XCTAssertEqual(draft.body, "body")
        XCTAssertEqual(draft.title, "Trip")
        XCTAssertEqual(draft.tagsText, "japan, 2027")
        XCTAssertEqual(draft.metadata, saved)
        XCTAssertFalse(draft.hasChanges)
    }

    func testASecondEditStartsFromWhatTheFirstOneSaved() throws {
        let file = VaultFileDTO(
            id: UUID(), path: "notes/a.md", contentType: "text/markdown", sizeBytes: 4, sha256: "",
            metadata: VaultNoteMetadataDTO(title: "Old", tags: ["old"]),
        )
        var first = try NoteDraft(note: note(), metadata: file.metadata)
        first.title = "New"
        first.tagsText = "new, tags"
        let saved = file.with(metadata: first.metadata)

        var second = try NoteDraft(note: note(), metadata: saved.metadata)
        XCTAssertFalse(second.hasChanges)
        second.body = "more"

        XCTAssertEqual(second.metadata, VaultNoteMetadataDTO(title: "New", tags: ["new", "tags"]))
        XCTAssertEqual(saved.id, file.id)
        XCTAssertEqual(saved.path, file.path)
    }

    func testEveryFieldCountsAsAChange() throws {
        let edits: [(String, (inout NoteDraft) -> Void)] = [
            ("body", { $0.body += "!" }),
            ("title", { $0.title = "Other" }),
            ("tags", { $0.tagsText = "a, b" }),
            ("to-do", { $0.isTodo = true }),
        ]
        for (name, edit) in edits {
            var draft = try NoteDraft(note: note(), metadata: VaultNoteMetadataDTO(title: "Trip", tags: ["a"]))
            edit(&draft)
            XCTAssertTrue(draft.hasChanges, name)
        }
    }

    func testDoneAndDueDateCountAsChanges() throws {
        let saved = VaultNoteMetadataDTO(title: "Call", isTodo: true, done: false, dueAt: due)
        var done = try NoteDraft(note: note(), metadata: saved)
        done.done = true
        XCTAssertTrue(done.hasChanges)

        var later = try NoteDraft(note: note(), metadata: saved)
        later.dueAt = due.addingTimeInterval(60)
        XCTAssertTrue(later.hasChanges)
    }

    func testWhatWouldSaveTheSameIsNotAChange() throws {
        var draft = try NoteDraft(note: note(), metadata: VaultNoteMetadataDTO(title: "Trip", tags: ["a", "b"]))
        draft.tagsText = "a,b , "
        draft.title = " Trip "
        draft.isTodo = true
        draft.isTodo = false
        XCTAssertFalse(draft.hasChanges)
    }

    func testBeforeAnyEditThereIsNothingToLose() {
        XCTAssertFalse(NoteDraft().hasChanges)
    }
}
