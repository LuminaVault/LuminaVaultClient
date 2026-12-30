// LuminaVaultClient/LuminaVaultClientTests/PersistentStoresTests.swift
//
// What waits on this device is still there after the app restarts. Uses the real
// stores, in the order a launch opens them, and removes only its own rows.
import SwiftData
import XCTest
@testable import LuminaVaultClient

@MainActor
final class PersistentStoresTests: XCTestCase {
    func testWaitingCapturesAndSyncChangesSurviveARestart() throws {
        let id = UUID()
        defer { try? removeRows(id) }
        let sync = ModelContext(SwiftDataStack.makePersistent())
        sync.insert(SyncOperation(id: id, tenantID: UUID(), type: .uploadFile))
        try sync.save()
        let captures = try ModelContext(CaptureQueue.makeProductionContainer())
        captures.insert(PendingCapture(
            id: id,
            captionText: "offline",
            imageData: Data(),
            contentType: "",
            fileExtension: "",
        ))
        try captures.save()

        let syncAfter = ModelContext(SwiftDataStack.makePersistent())
        let capturesAfter = try ModelContext(CaptureQueue.makeProductionContainer())

        XCTAssertEqual(
            try capturesAfter.fetchCount(FetchDescriptor<PendingCapture>(predicate: #Predicate { $0.id == id })),
            1,
        )
        XCTAssertEqual(
            try syncAfter.fetchCount(FetchDescriptor<SyncOperation>(predicate: #Predicate { $0.id == id })),
            1,
        )
    }

    private func removeRows(_ id: UUID) throws {
        let sync = ModelContext(SwiftDataStack.makePersistent())
        try sync.delete(model: SyncOperation.self, where: #Predicate { $0.id == id })
        try sync.save()
        let captures = try ModelContext(CaptureQueue.makeProductionContainer())
        try captures.delete(model: PendingCapture.self, where: #Predicate { $0.id == id })
        try captures.save()
    }
}
