// LuminaVaultClient/LuminaVaultClient/Features/Vault/NoteDraft.swift
//
// What the note editor holds: its fields, the note they started from, and
// whether anything in them would be lost by closing the editor.
import Foundation
import LuminaVaultShared

struct NoteDraft {
    var body = ""
    var title = ""
    var tagsText = ""
    var isTodo = false
    var done = false
    var hasDue = false
    var dueAt = Date.now.addingTimeInterval(3600)
    /// The text on screen when the edit began, which a save is checked
    /// against (E5.4). Nil only before the first edit.
    private(set) var base: NoteText?
    private var startMetadata = VaultNoteMetadataDTO()

    init() {}

    init(note: NoteText, metadata: VaultNoteMetadataDTO?) {
        base = note
        body = note.text
        title = metadata?.title ?? ""
        tagsText = (metadata?.tags ?? []).joined(separator: ", ")
        isTodo = metadata?.isTodo ?? false
        done = metadata?.done ?? false
        if let due = metadata?.dueAt {
            hasDue = true
            dueAt = due
        }
        startMetadata = self.metadata
    }

    /// What a save sends. The server replaces all of it, so a field left out
    /// is cleared.
    var metadata: VaultNoteMetadataDTO {
        let tags = tagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return VaultNoteMetadataDTO(
            title: title.isEmpty ? nil : title,
            tags: tags.isEmpty ? nil : tags,
            isTodo: isTodo ? true : nil,
            done: isTodo ? done : nil,
            dueAt: (isTodo && hasDue) ? dueAt : nil,
        )
    }

    /// Compares what would be saved, so a space after a comma or a switch
    /// turned on and off again is not a change.
    var hasChanges: Bool {
        guard let base else { return false }
        return body != base.text || metadata != startMetadata
    }
}

extension VaultFileDTO {
    /// The same file with the metadata that was just saved.
    func with(metadata: VaultNoteMetadataDTO) -> VaultFileDTO {
        VaultFileDTO(
            id: id, path: path, contentType: contentType, sizeBytes: sizeBytes, sha256: sha256,
            spaceId: spaceId, createdAt: createdAt, updatedAt: updatedAt, metadata: metadata,
            createdByUserId: createdByUserId, updatedByUserId: updatedByUserId,
        )
    }
}
