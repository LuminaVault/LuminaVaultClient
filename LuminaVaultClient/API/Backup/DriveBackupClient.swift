// LuminaVaultClient/LuminaVaultClient/API/Backup/DriveBackupClient.swift
//
// The scheduled backup to the user's own Google Drive. `drive.file` is one
// more scope on the Google grant Calendar and Gmail use, so connect returns
// the same one-field start response and the handoff reuses
// `CalendarConnectService`. Server contract (openapi.yaml):
//   GET    /v1/me/backup/drive          -> DriveBackupStatusDTO
//   PUT    /v1/me/backup/drive          -> DriveBackupStatusDTO
//   DELETE /v1/me/backup/drive          -> 204 No Content
//   POST   /v1/me/backup/drive/connect  -> CalendarConnectStartResponse
//   POST   /v1/me/backup/drive/run      -> DriveBackupRunResponse
// All of them are a 404 where the server has the backup turned off.

import Foundation
import LuminaVaultShared

protocol DriveBackupClientProtocol: Sendable {
    func status() async throws -> DriveBackupStatusDTO
    func save(_ request: DriveBackupPutRequest) async throws -> DriveBackupStatusDTO
    func connect() async throws -> CalendarConnectStartResponse
    func run() async throws -> DriveBackupRunResponse
    func disconnect() async throws
}

nonisolated enum DriveBackupEndpoints {
    nonisolated struct GetStatus: Endpoint {
        typealias Response = DriveBackupStatusDTO
        var path: String {
            "/v1/me/backup/drive"
        }

        var method: HTTPMethod {
            .get
        }
    }

    nonisolated struct Put: Endpoint {
        typealias Response = DriveBackupStatusDTO
        let request: DriveBackupPutRequest
        var path: String {
            "/v1/me/backup/drive"
        }

        var method: HTTPMethod {
            .put
        }

        var body: (any Encodable)? {
            request
        }
    }

    nonisolated struct Connect: Endpoint {
        typealias Response = CalendarConnectStartResponse
        var path: String {
            "/v1/me/backup/drive/connect"
        }

        var method: HTTPMethod {
            .post
        }
    }

    nonisolated struct Run: Endpoint {
        typealias Response = DriveBackupRunResponse
        var path: String {
            "/v1/me/backup/drive/run"
        }

        var method: HTTPMethod {
            .post
        }
    }

    nonisolated struct Disconnect: Endpoint {
        typealias Response = EmptyResponse
        var path: String {
            "/v1/me/backup/drive"
        }

        var method: HTTPMethod {
            .delete
        }
    }
}

final class DriveBackupHTTPClient: DriveBackupClientProtocol {
    private let client: BaseHTTPClient

    init(client: BaseHTTPClient) {
        self.client = client
    }

    func status() async throws -> DriveBackupStatusDTO {
        try await client.execute(DriveBackupEndpoints.GetStatus())
    }

    func save(_ request: DriveBackupPutRequest) async throws -> DriveBackupStatusDTO {
        try await client.execute(DriveBackupEndpoints.Put(request: request))
    }

    func connect() async throws -> CalendarConnectStartResponse {
        try await client.execute(DriveBackupEndpoints.Connect())
    }

    func run() async throws -> DriveBackupRunResponse {
        try await client.execute(DriveBackupEndpoints.Run())
    }

    func disconnect() async throws {
        _ = try await client.execute(DriveBackupEndpoints.Disconnect())
    }
}
