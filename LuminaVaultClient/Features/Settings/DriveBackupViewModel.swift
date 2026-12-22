// LuminaVaultClient/LuminaVaultClient/Features/Settings/DriveBackupViewModel.swift
//
// Settings → Privacy & Data → "Back up to Google Drive". Same rules and copy
// as the web card (`drive-backup.svelte.ts`): connecting is the opt-in, so a
// successful connect turns the schedule on and starts one backup. The OAuth
// handoff is injected so tests never open a browser.

import AuthenticationServices
import Foundation
import LuminaVaultShared
import UIKit

@Observable
@MainActor
final class DriveBackupViewModel {
    /// Opens the consent URL and returns once the app-scheme callback says
    /// `status=ok`; throws `CalendarConnectError` otherwise.
    typealias Handoff = @MainActor (URL) async throws -> Void

    static let title = "Back up to Google Drive"
    static let summary = "Lumina saves a full export to a \"Lumina Backups\" folder in your Google Drive "
        + "and keeps the last 3. It can only see files it created."
    static let disconnectNote = "Disconnecting stops backups. Copies already in your Drive stay there."
    static let pendingLine = "A backup is on its way. This can take a few minutes."
    static let intervals: [(days: Int, label: String)] = [
        (1, "Every day"), (7, "Every week"), (30, "Every month"),
    ]

    private(set) var status: DriveBackupStatusDTO?
    /// False once the server answered 404: it does not have the feature.
    private(set) var available = true
    private(set) var isWorking = false
    private(set) var error: String?
    /// `error` is about reading the status, so reading again may clear it.
    private(set) var canRetry = false
    /// What the last action did, e.g. "Backup started."
    private(set) var notice: String?

    /// A run we queued, as the `lastRunAt` from before it.
    private struct QueuedRun { let previousRunAt: Date? }
    private var queuedRun: QueuedRun?
    /// Google said yes, but no reload has confirmed it yet.
    private var unfinishedConnect = false
    /// Orders answers, so a slow read cannot overwrite something newer.
    private var lastTicket = 0
    private var shownTicket = 0
    /// Counts actions, so a load that one overtook does not touch its outcome.
    private var actions = 0

    private let client: any DriveBackupClientProtocol
    private let handoff: Handoff

    init(client: any DriveBackupClientProtocol, handoff: Handoff? = nil) {
        self.client = client
        self.handoff = handoff ?? Self.browserHandoff()
    }

    // MARK: - What the section shows

    /// Nothing until the server has answered: a 404 must not flash a title.
    var isVisible: Bool {
        available && (status != nil || error != nil)
    }

    /// A run we queued has not reported back yet. Its result needs a reload.
    var isRunPending: Bool {
        guard let queuedRun else { return false }
        return queuedRun.previousRunAt == status?.lastRunAt
    }

    /// Google wants a new sign-in. `lastStatus` is old news while a run is pending.
    var needsReconnect: Bool {
        guard let status else { return false }
        return status.needsReauth || (status.lastStatus == "needs_reauth" && !isRunPending)
    }

    /// There is a grant, working or not, so there is something to manage.
    var isLinked: Bool {
        status?.connected == true || needsReconnect
    }

    var connectLabel: String? {
        guard status != nil else { return nil }
        if needsReconnect {
            return "Reconnect Google Drive"
        }
        return isLinked ? nil : "Connect Google Drive"
    }

    var problem: String? {
        if needsReconnect {
            return "Google stopped accepting Lumina's access. Reconnect Google Drive. "
                + "If this happens every week, the Google app is still in testing mode."
        }
        guard let status, status.connected, !isRunPending else { return nil }
        switch status.lastStatus {
        case "quota": return "Your Google Drive is full, so the last backup didn't fit."
        case "too_large": return "Your vault is over 4 GB, too large to back up as one file."
        case "failed": return "The last backup failed." + (status.enabled ? " Lumina will try again." : "")
        default: return nil
        }
    }

    /// The last good copy, which a later failure does not take away.
    var lastBackupLine: String? {
        status.flatMap { Self.lastBackupLine($0) }
    }

    static func lastBackupLine(_ status: DriveBackupStatusDTO, now: Date = Date()) -> String? {
        guard let date = status.lastOkAt else { return nil }
        let when = now.timeIntervalSince(date) < 60 ? "just now" : date.formatted(.relative(presentation: .named))
        let size = status.lastBytes.map { ", " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return "Last backup \(when)\(size ?? "")."
    }

    // MARK: - Actions

    /// Reads the status. Starts nothing, unless a connect is still waiting for
    /// its first successful read; that is used up by the first load to get one.
    func load() async {
        guard !isWorking else { return }
        let finishing = unfinishedConnect
        guard await reload(), finishing else { return }
        await work { await finishConnect() }
    }

    func connect() async {
        await work {
            do {
                let start = try await client.connect()
                guard let url = URL(string: start.authorizeURL) else {
                    error = "Invalid authorization URL from server."
                    return
                }
                try await handoff(url)
            } catch CalendarConnectError.cancelled {
                return // They closed the browser: not an error, and nothing to start.
            } catch {
                self.error = Self.connectMessage(error)
                return
            }
            unfinishedConnect = true
            guard await reload() else { return }
            await finishConnect()
        }
    }

    func setEnabled(_ enabled: Bool) async {
        await work { await save(enabled: enabled, intervalDays: status?.intervalDays ?? 7) }
    }

    func setInterval(_ days: Int) async {
        await work { await save(enabled: status?.enabled ?? false, intervalDays: days) }
    }

    /// Whether a new run was queued: false when one from the last hour already
    /// covers it, `nil` when `error` says why it could not start.
    @discardableResult
    func runNow() async -> Bool? {
        var queued: Bool?
        await work {
            queued = await startRun()
            guard let queued else { return }
            notice = queued
                ? "Backup started."
                : "Lumina already started a backup within the last hour. Try again later."
        }
        return queued
    }

    func disconnect() async {
        await work {
            do {
                try await client.disconnect()
            } catch {
                // The schedule may be off and the last run forgotten all the same.
                try? await read()
                self.error = Self.message(error)
                return
            }
            queuedRun = nil
            // A failed re-read must not leave "Connected" on screen.
            if await !reload() {
                status = nil
            }
            notice = "Google Drive disconnected."
        }
    }

    // MARK: - Steps

    /// Runs one action at a time; a new one replaces the last one's outcome.
    @discardableResult
    private func work<T>(_ action: () async -> T) async -> T? {
        guard !isWorking else { return nil }
        isWorking = true
        defer { isWorking = false }
        actions += 1
        error = nil
        canRetry = false
        notice = nil
        unfinishedConnect = false
        return await action()
    }

    /// Connecting is the opt-in: schedule on, one backup started.
    private func finishConnect() async {
        unfinishedConnect = false
        guard let status, status.connected else {
            error = "Google did not grant Drive access. Connect again and tick the Google Drive box."
            return
        }
        let hadBackup = status.lastOkAt != nil
        if !status.enabled {
            guard await save(enabled: true, intervalDays: status.intervalDays) else { return }
        }
        guard let queued = await startRun() else { return }
        let done = hadBackup ? "Google Drive reconnected." : "Google Drive connected."
        // Not queued: one from the last hour covers it, and may have ended already.
        notice = queued ? "\(done) \(hadBackup ? "A backup" : "Your first backup") is on its way." : done
    }

    @discardableResult
    private func save(enabled: Bool, intervalDays: Int) async -> Bool {
        do {
            let saved = try await client.save(
                DriveBackupPutRequest(enabled: enabled, intervalDays: intervalDays),
            )
            show(saved, ticket: nextTicket())
            return true
        } catch {
            self.error = Self.message(error)
            return false
        }
    }

    private func startRun() async -> Bool? {
        do {
            let queued = try await client.run().queued
            if queued {
                queuedRun = QueuedRun(previousRunAt: status?.lastRunAt)
            } else {
                // The covering run may have ended since we last looked.
                try? await read()
            }
            return queued
        } catch {
            if Self.httpStatus(error) == 409 {
                try? await read()
                self.error = "Reconnect Google Drive to back up."
            } else {
                self.error = Self.message(error)
            }
            return nil
        }
    }

    /// Reads the status and reports how that went. True when it worked.
    private func reload() async -> Bool {
        let started = actions
        do {
            try await read()
            guard started == actions else { return false }
            available = true
            error = nil
            canRetry = false
            notice = nil
            return true
        } catch {
            guard started == actions, !error.isBenignCancellation else { return false }
            if Self.httpStatus(error) == 404 {
                available = false
                self.error = nil
                canRetry = false
            } else {
                self.error = Self.message(error)
                canRetry = true
            }
            return false
        }
    }

    private func read() async throws {
        let ticket = nextTicket()
        try await show(client.status(), ticket: ticket)
    }

    private func nextTicket() -> Int {
        lastTicket += 1
        return lastTicket
    }

    private func show(_ fresh: DriveBackupStatusDTO, ticket: Int) {
        guard ticket > shownTicket else { return }
        shownTicket = ticket
        status = fresh
    }

    // MARK: - Messages

    private static func httpStatus(_ error: Error) -> Int? {
        (error as? APIError)?.httpStatusCode
    }

    private static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private static func connectMessage(_ error: Error) -> String {
        if httpStatus(error) == 503 {
            return "Google Drive backup is not available on this server yet."
        }
        guard case let CalendarConnectError.declined(reason) = error else { return message(error) }
        switch reason {
        case "access_denied": return "You declined access in Google, so Google Drive was not connected."
        case "session_not_found": return "That connect attempt expired. Try again."
        case "exchange_failed": return "Google did not accept the sign-in. Try again."
        case "missing_code": return "Google did not finish the sign-in. Try again."
        case CalendarConnectError.accountMismatch:
            return "Lumina uses one Google account. To back up to a different one, disconnect Google Drive first, "
                + "and Calendar and Gmail too if they are connected."
        default: return "Google Drive could not be connected."
        }
    }

    /// The real handoff: ASWebAuthenticationSession anchored on the key window.
    private static func browserHandoff() -> Handoff {
        let service = CalendarConnectService()
        return { url in
            let scene = UIApplication.shared.connectedScenes
                .first { $0.activationState == .foregroundActive } as? UIWindowScene
            let anchor = scene?.keyWindow ?? ASPresentationAnchor()
            try await service.run(authorizeURL: url, presentationAnchor: anchor)
        }
    }
}
