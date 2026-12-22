// LuminaVaultClient/LuminaVaultClientTests/Mocks/MockDriveBackupClient.swift
// A scripted Google Drive backup server: calls change its state the way the
// real one does, and every call is recorded in order.

import Foundation
import LuminaVaultShared
@testable import LuminaVaultClient

@MainActor
final class MockDriveBackupClient: DriveBackupClientProtocol {
    enum Call: Equatable {
        case status, save(DriveBackupPutRequest), connect, run, disconnect
    }

    static let authorizeURL = "https://accounts.google.com/o/oauth2/auth?scope=drive.file"

    /// What the server knows. Tests set it to script the next answers.
    var current: DriveBackupStatusDTO
    var queued = true
    var statusError: Error?
    var saveError: Error?
    var connectError: Error?
    var runError: Error?
    var disconnectError: Error?
    /// Run once inside the call after its answer is fixed, so a test can let
    /// something newer overtake it.
    var whileReading: (() async -> Void)?
    var whileSaving: (() async -> Void)?
    var whileRunning: (() async -> Void)?
    private(set) var calls: [Call] = []

    init(_ current: DriveBackupStatusDTO = .fixture()) {
        self.current = current
    }

    var runs: Int {
        calls.count(where: { $0 == .run })
    }

    func status() async throws -> DriveBackupStatusDTO {
        calls.append(.status)
        let answer = current
        let failure = statusError
        if let hook = whileReading {
            whileReading = nil
            await hook()
        }
        try Task.checkCancellation() // as URLSession does
        if let failure {
            throw failure
        }
        return answer
    }

    func save(_ request: DriveBackupPutRequest) async throws -> DriveBackupStatusDTO {
        calls.append(.save(request))
        if let hook = whileSaving {
            whileSaving = nil
            await hook()
        }
        try Task.checkCancellation()
        if let saveError {
            throw saveError
        }
        current = current.with(enabled: request.enabled, intervalDays: request.intervalDays)
        return current
    }

    func connect() async throws -> CalendarConnectStartResponse {
        calls.append(.connect)
        if let connectError {
            throw connectError
        }
        return CalendarConnectStartResponse(authorizeURL: Self.authorizeURL)
    }

    func run() async throws -> DriveBackupRunResponse {
        calls.append(.run)
        if let hook = whileRunning {
            whileRunning = nil
            await hook()
        }
        try Task.checkCancellation()
        if let runError {
            throw runError
        }
        return DriveBackupRunResponse(queued: queued)
    }

    func disconnect() async throws {
        calls.append(.disconnect)
        if let disconnectError {
            throw disconnectError
        }
        current = .fixture()
    }
}

nonisolated extension DriveBackupStatusDTO {
    /// A user who never set it up, unless told otherwise.
    static func fixture(
        enabled: Bool = false,
        intervalDays: Int = 7,
        connected: Bool = false,
        needsReauth: Bool = false,
        accountEmail: String? = nil,
        lastRunAt: Date? = nil,
        lastStatus: String? = nil,
        lastOkAt: Date? = nil,
        lastBytes: Int64? = nil,
    ) -> DriveBackupStatusDTO {
        DriveBackupStatusDTO(
            enabled: enabled,
            intervalDays: intervalDays,
            connected: connected,
            needsReauth: needsReauth,
            accountEmail: accountEmail,
            lastRunAt: lastRunAt,
            lastStatus: lastStatus,
            lastOkAt: lastOkAt,
            lastBytes: lastBytes,
        )
    }

    /// Connected and on, last run two hours ago. A token Google rejected
    /// (`needsReauth`) is never `connected`: the server does not send both.
    static func linked(
        enabled: Bool = true,
        needsReauth: Bool = false,
        lastStatus: String? = "ok",
        lastOkAt: Date? = Date(timeIntervalSinceNow: -7200),
    ) -> DriveBackupStatusDTO {
        .fixture(
            enabled: enabled,
            connected: !needsReauth,
            needsReauth: needsReauth,
            accountEmail: "me@example.com",
            lastRunAt: Date(timeIntervalSinceNow: -7200),
            lastStatus: lastStatus,
            lastOkAt: lastOkAt,
            lastBytes: lastOkAt == nil ? nil : 12_400_000,
        )
    }

    func with(enabled: Bool, intervalDays: Int) -> DriveBackupStatusDTO {
        .fixture(
            enabled: enabled,
            intervalDays: intervalDays,
            connected: connected,
            needsReauth: needsReauth,
            accountEmail: accountEmail,
            lastRunAt: lastRunAt,
            lastStatus: lastStatus,
            lastOkAt: lastOkAt,
            lastBytes: lastBytes,
        )
    }
}
