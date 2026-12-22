// LuminaVaultClient/LuminaVaultClient/API/Vault/VaultHTTPClient.swift
import Foundation

final class VaultHTTPClient: VaultClientProtocol {
    private let client: BaseHTTPClient

    init(client: BaseHTTPClient) { self.client = client }

    func createVault() async throws -> VaultStatusResponse {
        try await client.execute(VaultEndpoints.Create())
    }

    func status() async throws -> VaultStatusResponse {
        try await client.execute(VaultEndpoints.Status())
    }

    // MARK: - HER-105

    func listFiles(
        spaceSlug: String?,
        q: String?,
        before: Date?,
        after: Date?,
        limit: Int?
    ) async throws -> VaultFileListResponse {
        try await client.execute(VaultEndpoints.ListFiles(
            spaceSlug: spaceSlug, q: q, before: before, after: after, limit: limit,
        ))
    }

    func readFile(relativePath: String) async throws -> (Data, String) {
        let escaped = VaultEndpoints.DeleteFile.escape(relativePath)
        return try await client.fetchBytes(path: "/v1/vault/files/\(escaped)")
    }

    func readFileIfPresent(relativePath: String) async throws -> (Data, String)? {
        let escaped = VaultEndpoints.DeleteFile.escape(relativePath)
        do {
            return try await client.fetchBytes(path: "/v1/vault/files/\(escaped)", expectsNotFound: true)
        } catch APIError.httpError(statusCode: 404, data: _) {
            return nil
        }
    }

    func moveFile(from: String, to: String) async throws -> VaultFileDTO {
        try await moveFile(from: from, to: to, idempotencyKey: nil)
    }

    func deleteFile(relativePath: String) async throws {
        try await deleteFile(relativePath: relativePath, idempotencyKey: nil)
    }

    // HER-39 — sync-engine entrypoints. The SyncManager replays queued
    // operations with a stable `idempotencyKey` so the server's idempotency
    // middleware returns the cached response on retry.

    func moveFile(from: String, to: String, idempotencyKey: UUID?) async throws -> VaultFileDTO {
        try await client.execute(VaultEndpoints.MoveFile(from: from, to: to, idempotencyKey: idempotencyKey))
    }

    func deleteFile(relativePath: String, idempotencyKey: UUID?) async throws {
        _ = try await client.execute(VaultEndpoints.DeleteFile(relativePath: relativePath, idempotencyKey: idempotencyKey))
    }

    // HER-212 — binary ZIP response, so go through fetchBytes rather than
    // the JSON Endpoint pipeline. Returns the raw archive + Content-Type.
    func exportVault() async throws -> (Data, String) {
        try await client.fetchBytes(path: "/v1/vault/export")
    }

    func documentLinks(vaultFileID: UUID) async throws -> VaultLinksResponse {
        try await client.execute(VaultEndpoints.DocumentLinks(vaultFileID: vaultFileID))
    }

    func listTrash() async throws -> [VaultTrashItem] {
        try await client.execute(VaultEndpoints.TrashList()).items
    }

    func restoreTrash(id: UUID) async throws -> VaultFileDTO {
        try await client.execute(VaultEndpoints.TrashRestore(id: id))
    }

    func deleteTrashForever(id: UUID) async throws {
        _ = try await client.execute(VaultEndpoints.TrashDelete(id: id))
    }

    // MARK: - Backlog E4.5 history

    func history(path: String) async throws -> [VaultHistoryVersion] {
        try await client.execute(VaultEndpoints.History(filePath: path, limit: nil, before: nil)).versions
    }

    func readVersion(sha: String, path: String) async throws -> (Data, String) {
        try await client.fetchBytes(path: VaultEndpoints.versionPath(sha: sha, filePath: path))
    }

    func restoreVersion(sha: String, path: String, ifMatch: String?) async throws -> VaultFileDTO {
        try await client.execute(VaultEndpoints.VersionRestore(sha: sha, filePath: path, ifMatch: ifMatch))
    }

    func dailyNote(tz: String?) async throws -> VaultFileDTO {
        try await client.execute(VaultEndpoints.DailyNote(tz: tz))
    }

    func seedTemplates() async throws -> VaultTemplatesSeedResponse {
        try await client.execute(VaultEndpoints.TemplatesSeed())
    }

    func noteFromTemplate(_ request: VaultFromTemplateRequest) async throws -> VaultFileDTO {
        try await client.execute(VaultEndpoints.NoteFromTemplate(request: request))
    }

    // MARK: - Backlog E8.5 properties (read-only)

    func propertyTypes() async throws -> VaultPropertyTypes? {
        do {
            return VaultPropertyTypes(try await client.execute(VaultEndpoints.PropertyTypes()).types)
        } catch APIError.httpError(statusCode: 404, data: _) {
            return nil
        }
    }

    func fileProperties(path: String) async throws -> VaultFileProperties? {
        try await client.execute(VaultEndpoints.FileProperties(filePath: path)).files.first { $0.path == path }
    }

    func listViews() async throws -> [VaultSavedView] {
        try await client.execute(VaultEndpoints.Views()).views
    }

    func query(_ request: VaultQueryRequest) async throws -> VaultQueryResponse {
        try await client.execute(VaultEndpoints.Query(request: request))
    }
}
