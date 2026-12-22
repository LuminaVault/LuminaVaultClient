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
    static let intervals: [(days: Int, label: String)] = [
        (1, "Every day"), (7, "Every week"), (30, "Every month"),
    ]

    private(set) var status: DriveBackupStatusDTO?
    /// False once the server answered 404: it does not have the feature.
    private(set) var available = true
    enum Action { case connect, schedule, interval, run, disconnect }

    /// The action under way; there is only ever one.
    private(set) var working: Action?
    private(set) var error: String?
    /// `error` is about reading the status, so reading again may clear it.
    private(set) var canRetry = false
    /// What the last action did, e.g. "Backup started."
    private(set) var notice: String?
    /// Counts what went well, for the haptic. "Already started" is no success.
    private(set) var successes = 0

    /// A run we queued, as the `lastRunAt` from before it.
    private struct QueuedRun { let previousRunAt: Date? }
    private var queuedRun: QueuedRun?
    /// Google said yes, but the backup that goes with it has not been asked
    /// for. Kept until it is, or the server refuses, or the person disconnects
    /// or starts a backup.
    private struct PendingConnect {
        /// Why it is waiting.
        var message: String?
        /// They set the switch themselves since, so leave it alone.
        var scheduleChosen = false
    }

    private var pendingConnect: PendingConnect?
    private var loads = 0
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

    var isWorking: Bool {
        working != nil
    }

    var isLoading: Bool {
        loads > 0
    }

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

    /// Not while the notice says the same.
    var pendingLine: String? {
        guard isRunPending, problem == nil, notice?.hasSuffix(Self.onItsWay) != true else { return nil }
        return "A backup is on its way. This can take a few minutes."
    }

    private static let onItsWay = "is on its way."

    /// The last good copy, which a later failure does not take away.
    var lastBackupLine: String? {
        status.flatMap { Self.lastBackupLine($0, afterProblem: problem != nil) }
    }

    static func lastBackupLine(
        _ status: DriveBackupStatusDTO,
        afterProblem: Bool = false,
        now: Date = Date(),
    ) -> String? {
        guard let date = status.lastOkAt else { return nil }
        let when = now.timeIntervalSince(date) < 60 ? "just now" : date.formatted(.relative(presentation: .named))
        let size = status.lastBytes.map { ", " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        return "\(afterProblem ? "Last good backup" : "Last backup") \(when)\(size ?? "")."
    }

    // MARK: - Actions

    /// Reads the status. Starts nothing, unless a connect is still pending;
    /// the first load to succeed finishes it.
    func load() async {
        guard !isWorking else { return }
        loads += 1
        let loaded = await reload()
        loads -= 1
        guard loaded, pendingConnect != nil else { return }
        await work(.connect) { await finishConnect() }
    }

    func connect() async {
        await work(.connect) {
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
                if !error.isBenignCancellation {
                    self.error = Self.connectMessage(error)
                }
                return
            }
            pendingConnect = PendingConnect()
            guard await reload() else {
                pendingConnect?.message = error
                return
            }
            await finishConnect()
        }
    }

    func setEnabled(_ enabled: Bool) async {
        await work(.schedule) {
            guard await save(enabled: enabled, intervalDays: status?.intervalDays ?? 7) else { return }
            pendingConnect?.scheduleChosen = true
        }
    }

    func setInterval(_ days: Int) async {
        await work(.interval) { await save(enabled: status?.enabled ?? false, intervalDays: days) }
    }

    /// Whether a new run was queued: false when one from the last hour already
    /// covers it, `nil` when `error` says why it could not start.
    @discardableResult
    func runNow() async -> Bool? {
        var queued: Bool?
        await work(.run) {
            pendingConnect = nil
            queued = await startRun()
            guard let queued else { return }
            successes += queued ? 1 : 0
            notice = queued
                ? "Backup started."
                : "Lumina already started a backup within the last hour. Try again later."
        }
        return queued
    }

    func disconnect() async {
        await work(.disconnect) {
            pendingConnect = nil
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
                shownTicket = lastTicket // nor may a read from before bring it back
            }
            notice = "Google Drive disconnected."
            successes += 1
        }
    }

    // MARK: - Steps

    /// Runs one action at a time; a new one replaces the last one's outcome.
    private func work(_ action: Action, _ steps: () async -> Void) async {
        guard !isWorking else { return }
        working = action
        defer { working = nil }
        actions += 1
        error = nil
        canRetry = false
        notice = nil
        await steps()
        guard let pendingConnect else { return }
        // Still to be finished, which takes a load: keep Retry within reach.
        error = error ?? pendingConnect.message ?? "Could not finish connecting Google Drive."
        canRetry = true
    }

    /// In a task of its own: leaving the screen or letting go of a pull to
    /// refresh cancels the load that got here, and must not stop this halfway.
    private func finishConnect() async {
        await Task { await turnOnAndBackUp() }.value
    }

    /// Connecting is the opt-in: schedule on, one backup started.
    private func turnOnAndBackUp() async {
        guard let pending = pendingConnect else { return }
        guard let status, status.connected else {
            pendingConnect = nil
            error = "Google did not grant Drive access. Connect again and tick the Google Drive box."
            return
        }
        let hadBackup = status.lastOkAt != nil
        if !status.enabled, !pending.scheduleChosen {
            guard await save(enabled: true, intervalDays: status.intervalDays) else { return }
        }
        // Before asking: an answer that gets lost must not mean a second backup.
        pendingConnect = nil
        guard let queued = await startRun() else { return }
        successes += 1
        let done = hadBackup ? "Google Drive reconnected." : "Google Drive connected."
        // Not queued: one from the last hour covers it, and may have ended already.
        notice = queued ? "\(done) \(hadBackup ? "A backup" : "Your first backup") \(Self.onItsWay)" : done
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
            if error.isBenignCancellation {
                return false
            }
            self.error = Self.message(error)
            // A 4xx is the server's last word; anything else may work next time.
            if let code = Self.httpStatus(error), (400 ..< 500).contains(code), working == .connect {
                pendingConnect = nil
            }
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
            if error.isBenignCancellation {
                return nil
            }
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
        let ticket = nextTicket()
        do {
            try await show(client.status(), ticket: ticket)
            guard started == actions else { return false }
            available = true
            error = nil
            canRetry = false
            notice = nil
            return true
        } catch {
            guard started == actions, ticket > shownTicket, !error.isBenignCancellation else { return false }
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
