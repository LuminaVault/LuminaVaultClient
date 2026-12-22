// LuminaVaultClient/LuminaVaultClientTests/DriveBackupViewModelTests.swift
//
// Settings → Privacy & Data → "Back up to Google Drive". The OAuth handoff is
// injected, so no browser opens.
//
// Async on purpose: synchronous @MainActor XCTest methods crash this host.
// swiftformat:disable redundantAsync

import LuminaVaultShared
import XCTest
@testable import LuminaVaultClient

@MainActor
final class DriveBackupViewModelTests: XCTestCase {
    private static let mismatch =
        "Lumina uses one Google account. To back up to a different one, disconnect Google Drive first, "
            + "and Calendar and Gmail too if they are connected."

    private func http(_ status: Int) -> APIError {
        .httpError(statusCode: status, data: Data())
    }

    /// Loaded, with a handoff after which the server says `after`.
    private func loaded(
        _ client: MockDriveBackupClient,
        grants after: DriveBackupStatusDTO,
    ) async -> DriveBackupViewModel {
        let vm = DriveBackupViewModel(client: client, handoff: { _ in client.current = after })
        await vm.load()
        return vm
    }

    // MARK: - Load

    func testNothingShowsBeforeTheFirstAnswer() async {
        let vm = DriveBackupViewModel(client: MockDriveBackupClient())
        XCTAssertFalse(vm.isVisible)
    }

    func testServerWithoutTheFeatureHidesTheSection() async {
        let client = MockDriveBackupClient()
        client.statusError = http(404)
        let vm = DriveBackupViewModel(client: client)

        await vm.load()

        XCTAssertFalse(vm.available)
        XCTAssertFalse(vm.isVisible)
        XCTAssertNil(vm.error)
    }

    func testLoadFillsStatus() async {
        let client = MockDriveBackupClient(.linked())
        let vm = DriveBackupViewModel(client: client)

        await vm.load()

        XCTAssertEqual(vm.status, client.current)
        XCTAssertTrue(vm.isVisible)
        XCTAssertTrue(vm.isLinked)
        XCTAssertNil(vm.connectLabel)
        XCTAssertNil(vm.problem)
        XCTAssertEqual(client.calls, [.status])
    }

    func testAnyOtherLoadErrorIsShownWithARetry() async {
        let client = MockDriveBackupClient(.linked())
        client.statusError = http(500)
        let vm = DriveBackupViewModel(client: client)

        await vm.load()
        XCTAssertTrue(vm.isVisible)
        XCTAssertTrue(vm.canRetry)
        XCTAssertNotNil(vm.error)

        client.statusError = nil
        await vm.load()
        XCTAssertFalse(vm.canRetry)
        XCTAssertNil(vm.error)
        XCTAssertNotNil(vm.status)
    }

    func testCancelledLoadIsNotAnError() async {
        let client = MockDriveBackupClient()
        client.statusError = CancellationError()
        let vm = DriveBackupViewModel(client: client)

        await vm.load()

        XCTAssertNil(vm.error)
        XCTAssertFalse(vm.isVisible)
    }

    func testASlowLoadDoesNotUndoANewerSave() async {
        let client = MockDriveBackupClient(.linked(enabled: false))
        let vm = DriveBackupViewModel(client: client)
        await vm.load()
        client.whileReading = { await vm.setEnabled(true) }

        await vm.load()

        XCTAssertEqual(vm.status?.enabled, true)
    }

    // MARK: - Settings

    func testTogglingSendsThePut() async {
        let client = MockDriveBackupClient(.linked(enabled: false))
        let vm = DriveBackupViewModel(client: client)
        await vm.load()

        await vm.setEnabled(true)

        XCTAssertEqual(client.calls.last, .save(DriveBackupPutRequest(enabled: true, intervalDays: 7)))
        XCTAssertEqual(vm.status?.enabled, true)
        XCTAssertFalse(vm.isWorking)
    }

    func testPickingAnIntervalKeepsTheSwitch() async {
        let client = MockDriveBackupClient(.linked())
        let vm = DriveBackupViewModel(client: client)
        await vm.load()

        await vm.setInterval(30)

        XCTAssertEqual(client.calls.last, .save(DriveBackupPutRequest(enabled: true, intervalDays: 30)))
        XCTAssertEqual(vm.status?.intervalDays, 30)
    }

    func testAFailedSaveKeepsTheOldSettings() async {
        let client = MockDriveBackupClient(.linked(enabled: false))
        client.saveError = http(500)
        let vm = DriveBackupViewModel(client: client)
        await vm.load()

        await vm.setEnabled(true)

        XCTAssertEqual(vm.status?.enabled, false)
        XCTAssertNotNil(vm.error)
        XCTAssertFalse(vm.canRetry, "Retry reloads; it would not save")
    }

    // MARK: - Connect

    func testConnectingOpensGoogleTurnsTheScheduleOnAndStartsOneBackup() async {
        let client = MockDriveBackupClient()
        var opened: [URL] = []
        let vm = DriveBackupViewModel(client: client, handoff: { url in
            opened.append(url)
            client.current = .linked(enabled: false, lastStatus: nil, lastOkAt: nil)
        })
        await vm.load()
        XCTAssertEqual(vm.connectLabel, "Connect Google Drive")

        await vm.connect()

        XCTAssertEqual(opened.map(\.absoluteString), [MockDriveBackupClient.authorizeURL])
        XCTAssertEqual(client.calls, [
            .status, .connect, .status, .save(DriveBackupPutRequest(enabled: true, intervalDays: 7)), .run,
        ])
        XCTAssertEqual(vm.notice, "Google Drive connected. Your first backup is on its way.")
        XCTAssertEqual(vm.successes, 1)
        XCTAssertTrue(vm.isRunPending)
        XCTAssertNil(vm.pendingLine, "the notice says it already")
        XCTAssertNil(vm.error)
        XCTAssertFalse(vm.isWorking)
    }

    func testLoadingAgainNeverRepeatsTheBackup() async {
        let client = MockDriveBackupClient()
        let vm = await loaded(client, grants: .linked(enabled: false))
        await vm.connect()

        await vm.load()
        await vm.load()

        XCTAssertEqual(client.runs, 1)
    }

    func testReconnectingWithTheScheduleOnOnlyStartsABackup() async {
        let client = MockDriveBackupClient(.linked(needsReauth: true, lastStatus: "needs_reauth"))
        let vm = await loaded(client, grants: .linked(lastStatus: "needs_reauth"))
        XCTAssertEqual(vm.connectLabel, "Reconnect Google Drive")

        await vm.connect()

        XCTAssertEqual(client.calls, [.status, .connect, .status, .run])
        XCTAssertEqual(vm.notice, "Google Drive reconnected. A backup is on its way.")
        // The old result stands until the new run ends; it must not nag.
        XCTAssertFalse(vm.needsReconnect)
        XCTAssertNil(vm.problem)
    }

    func testConnectingWhenARecentRunCoversItPromisesNothing() async {
        for (lastOkAt, copy) in [
            (nil, "Google Drive connected."),
            (Date(timeIntervalSinceNow: -7200), "Google Drive reconnected."),
        ] as [(Date?, String)] {
            let client = MockDriveBackupClient()
            client.queued = false
            let vm = await loaded(client, grants: .linked(lastOkAt: lastOkAt))

            await vm.connect()

            XCTAssertEqual(vm.notice, copy)
            XCTAssertFalse(vm.isRunPending)
        }
    }

    func testTheDriveBoxLeftUntickedStartsNothing() async {
        let client = MockDriveBackupClient()
        let vm = await loaded(client, grants: .fixture())

        await vm.connect()

        XCTAssertEqual(
            vm.error,
            "Google did not grant Drive access. Connect again and tick the Google Drive box.",
        )
        XCTAssertEqual(client.calls, [.status, .connect, .status])
        XCTAssertNil(vm.notice)
    }

    func testACancelledSignInIsSilentAndStartsNothing() async {
        let client = MockDriveBackupClient()
        let vm = DriveBackupViewModel(client: client, handoff: { _ in throw CalendarConnectError.cancelled })
        await vm.load()

        await vm.connect()
        await vm.load()

        XCTAssertNil(vm.error)
        XCTAssertNil(vm.notice)
        XCTAssertEqual(client.calls, [.status, .connect, .status])
    }

    func testGooglesReasonsHaveTheirOwnWords() async {
        let copy: [String?: String] = [
            "access_denied": "You declined access in Google, so Google Drive was not connected.",
            "session_not_found": "That connect attempt expired. Try again.",
            "exchange_failed": "Google did not accept the sign-in. Try again.",
            "missing_code": "Google did not finish the sign-in. Try again.",
            "account_mismatch": Self.mismatch,
            "something_new": "Google Drive could not be connected.",
            nil: "Google Drive could not be connected.",
        ]
        for (reason, text) in copy {
            let client = MockDriveBackupClient()
            let vm = DriveBackupViewModel(client: client, handoff: { _ in throw CalendarConnectError.declined(reason) })
            await vm.load()

            await vm.connect()

            XCTAssertEqual(vm.error, text)
            XCTAssertEqual(client.runs, 0)
        }
    }

    func testAServerWithoutGoogleSaysSo() async {
        let client = MockDriveBackupClient()
        client.connectError = http(503)
        let vm = DriveBackupViewModel(client: client, handoff: { _ in XCTFail("nothing to open") })
        await vm.load()

        await vm.connect()

        XCTAssertEqual(vm.error, "Google Drive backup is not available on this server yet.")
    }

    func testAFailedReloadAfterGoogleFinishesOnRetryOnce() async {
        let client = MockDriveBackupClient()
        let vm = DriveBackupViewModel(client: client, handoff: { _ in
            client.current = .linked(enabled: false, lastOkAt: nil)
            client.statusError = self.http(500)
        })
        await vm.load()
        await vm.connect()
        XCTAssertTrue(vm.canRetry)
        XCTAssertEqual(client.runs, 0)

        client.statusError = nil
        await vm.load()
        XCTAssertEqual(vm.notice, "Google Drive connected. Your first backup is on its way.")
        await vm.load()
        XCTAssertEqual(client.runs, 1)
    }

    func testAFailedSaveAfterConnectingStartsNoBackup() async {
        let client = MockDriveBackupClient()
        client.saveError = http(500)
        let vm = await loaded(client, grants: .linked(enabled: false))

        await vm.connect()

        XCTAssertNotNil(vm.error)
        XCTAssertEqual(client.runs, 0)
        XCTAssertNil(vm.notice)
    }

    // MARK: - A sign-in that is not finished yet

    /// Signed in with Google, but the first reload failed: nothing started yet.
    private func unfinished(
        _ client: MockDriveBackupClient,
        after: DriveBackupStatusDTO = .linked(enabled: false, lastOkAt: nil),
    ) async -> DriveBackupViewModel {
        var signIns = 0
        let vm = DriveBackupViewModel(client: client, handoff: { _ in
            signIns += 1
            if signIns > 1 {
                throw CalendarConnectError.cancelled
            }
            client.current = after
            client.statusError = self.http(500)
        })
        await vm.load()
        await vm.connect()
        XCTAssertEqual(client.runs, 0)
        XCTAssertTrue(vm.canRetry)
        client.statusError = nil
        return vm
    }

    func testACancelledLoadKeepsAnUnfinishedConnect() async {
        let client = MockDriveBackupClient()
        let vm = await unfinished(client)

        let load = Task { await vm.load() }
        client.whileReading = { load.cancel() }
        await load.value
        XCTAssertEqual(client.runs, 0)

        await vm.load()
        await vm.load()
        XCTAssertEqual(client.runs, 1)
        XCTAssertEqual(vm.notice, nil, "the second load is an ordinary one")
    }

    func testFinishingSurvivesTheCancelledLoadThatStartedIt() async {
        let client = MockDriveBackupClient()
        let vm = await unfinished(client)

        let load = Task { await vm.load() }
        client.whileSaving = { load.cancel() }
        await load.value

        XCTAssertEqual(client.runs, 1)
        XCTAssertEqual(vm.notice, "Google Drive connected. Your first backup is on its way.")
        XCTAssertNil(vm.error)
        await vm.load()
        XCTAssertEqual(client.runs, 1)
    }

    func testACancelledSecondSignInKeepsTheFirst() async {
        let client = MockDriveBackupClient()
        let vm = await unfinished(client)

        await vm.connect()
        XCTAssertEqual(client.runs, 0, "a cancelled sign-in starts nothing")
        XCTAssertTrue(vm.canRetry, "the first one still needs a reload")

        await vm.load()
        await vm.load()
        XCTAssertEqual(client.runs, 1)
    }

    func testChangingTheIntervalKeepsAnUnfinishedConnect() async {
        let client = MockDriveBackupClient(.linked(needsReauth: true))
        let vm = await unfinished(client, after: .linked())

        await vm.setInterval(30)
        XCTAssertTrue(vm.canRetry)

        await vm.load()
        await vm.load()
        XCTAssertEqual(client.runs, 1)
        XCTAssertEqual(vm.status?.intervalDays, 30)
    }

    func testTurningTheScheduleOffWhileUnfinishedStands() async {
        let client = MockDriveBackupClient(.linked(needsReauth: true))
        let vm = await unfinished(client, after: .linked())

        await vm.setEnabled(false)
        await vm.load()

        XCTAssertEqual(vm.status?.enabled, false)
        XCTAssertEqual(client.runs, 1)
    }

    func testDisconnectingOrBackingUpEndsAnUnfinishedConnect() async {
        let disconnected = MockDriveBackupClient(.linked(needsReauth: true))
        var vm = await unfinished(disconnected, after: .linked())
        await vm.disconnect()
        await vm.load()
        XCTAssertEqual(disconnected.runs, 0)

        let started = MockDriveBackupClient(.linked(needsReauth: true))
        vm = await unfinished(started, after: .linked())
        await vm.runNow()
        await vm.load()
        XCTAssertEqual(started.runs, 1)
    }

    func testAnUnansweredSaveIsTriedAgainAndARefusedOneIsNot() async {
        for (failure, runs) in [
            (CancellationError(), 1), (http(502), 1), (http(400), 0),
        ] as [(Error, Int)] {
            let client = MockDriveBackupClient()
            client.saveError = failure
            let vm = await loaded(client, grants: .linked(enabled: false))
            await vm.connect()
            XCTAssertEqual(client.runs, 0)

            client.saveError = nil
            await vm.load()
            XCTAssertEqual(client.runs, runs, "\(failure)")
        }
    }

    func testCancelledRequestsShowNoSystemText() async {
        let client = MockDriveBackupClient(.linked())
        client.saveError = CancellationError()
        client.runError = CancellationError()
        let vm = DriveBackupViewModel(client: client)
        await vm.load()

        await vm.setEnabled(false)
        XCTAssertNil(vm.error)
        await vm.runNow()
        XCTAssertNil(vm.error)
        XCTAssertNil(vm.notice)
    }

    // MARK: - At the same time

    func testADoubleTapStartsOneAction() async {
        let client = MockDriveBackupClient(.linked())
        let vm = DriveBackupViewModel(client: client)
        await vm.load()
        client.whileRunning = {
            XCTAssertEqual(vm.working, .run)
            await vm.runNow()
            await vm.connect()
        }

        await vm.runNow()

        XCTAssertEqual(client.calls, [.status, .run])
        XCTAssertNil(vm.working)
    }

    func testOverlappingLoadsFinishAConnectOnce() async {
        let client = MockDriveBackupClient()
        let vm = await unfinished(client)
        client.whileReading = { await vm.load() }

        await vm.load()

        XCTAssertEqual(client.runs, 1)
        XCTAssertEqual(vm.notice, "Google Drive connected. Your first backup is on its way.")
    }

    func testAnOlderFailedLoadDoesNotHideANewerAnswer() async {
        for code in [404, 500] {
            let client = MockDriveBackupClient(.linked())
            client.statusError = http(code)
            let vm = DriveBackupViewModel(client: client)
            client.whileReading = {
                XCTAssertTrue(vm.isLoading)
                client.statusError = nil
                await vm.load()
            }

            await vm.load()

            XCTAssertNil(vm.error)
            XCTAssertTrue(vm.isVisible)
            XCTAssertFalse(vm.isLoading)
        }
    }

    // MARK: - Back up now

    func testRunNowIsPendingUntilTheServerReportsANewRun() async {
        let client = MockDriveBackupClient(.linked(lastStatus: "quota"))
        let vm = DriveBackupViewModel(client: client)
        await vm.load()
        XCTAssertNotNil(vm.problem)

        let queued = await vm.runNow()

        XCTAssertEqual(queued, true)
        XCTAssertEqual(vm.successes, 1)
        XCTAssertEqual(vm.pendingLine, "A backup is on its way. This can take a few minutes.")
        XCTAssertEqual(vm.notice, "Backup started.")
        XCTAssertTrue(vm.isRunPending)
        XCTAssertNil(vm.problem, "the old result is not news any more")

        await vm.load()
        XCTAssertTrue(vm.isRunPending)

        client.current = .fixture(enabled: true, connected: true, lastRunAt: Date(), lastStatus: "failed")
        await vm.load()
        XCTAssertFalse(vm.isRunPending)
        XCTAssertNotNil(vm.problem)
    }

    func testRunNowWithinTheHourSaysWhy() async {
        let client = MockDriveBackupClient(.linked())
        client.queued = false
        let vm = DriveBackupViewModel(client: client)
        await vm.load()

        let queued = await vm.runNow()

        XCTAssertEqual(queued, false)
        XCTAssertEqual(vm.notice, "Lumina already started a backup within the last hour. Try again later.")
        XCTAssertFalse(vm.isRunPending)
        XCTAssertEqual(vm.successes, 0, "no success haptic")
        XCTAssertEqual(client.calls, [.status, .run, .status], "the covering run may have ended")
    }

    func testRunNowWithoutAGrantReloadsAndAsksToReconnect() async {
        let client = MockDriveBackupClient(.linked())
        client.runError = http(409)
        let vm = DriveBackupViewModel(client: client)
        await vm.load()
        client.current = .linked(needsReauth: true)

        let queued = await vm.runNow()

        XCTAssertNil(queued)
        XCTAssertEqual(vm.error, "Reconnect Google Drive to back up.")
        XCTAssertTrue(vm.needsReconnect)
    }

    // MARK: - Disconnect

    func testDisconnectReloadsAndForgetsThePendingRun() async {
        let client = MockDriveBackupClient(.linked())
        let vm = DriveBackupViewModel(client: client)
        await vm.load()
        await vm.runNow()

        await vm.disconnect()

        XCTAssertFalse(vm.isLinked)
        XCTAssertFalse(vm.isRunPending)
        XCTAssertEqual(vm.notice, "Google Drive disconnected.")
        XCTAssertNil(vm.error)
    }

    func testAFailedDisconnectReloadsAndKeepsTheError() async {
        let client = MockDriveBackupClient(.linked())
        client.disconnectError = http(500)
        let vm = DriveBackupViewModel(client: client)
        await vm.load()
        client.current = .linked(enabled: false)

        await vm.disconnect()

        XCTAssertNotNil(vm.error)
        XCTAssertNil(vm.notice)
        XCTAssertEqual(vm.status?.enabled, false, "the schedule may be off all the same")
    }

    func testDisconnectedButUnreadableDoesNotStaySayingConnected() async {
        let client = MockDriveBackupClient(.linked())
        let vm = DriveBackupViewModel(client: client)
        await vm.load()
        client.statusError = http(500)

        await vm.disconnect()

        XCTAssertNil(vm.status)
        XCTAssertTrue(vm.canRetry)
        XCTAssertTrue(vm.isVisible)
    }

    func testAStaleReadDoesNotBringBackConnected() async {
        let client = MockDriveBackupClient(.linked())
        let vm = DriveBackupViewModel(client: client)
        await vm.load()
        client.whileReading = {
            client.statusError = self.http(500)
            await vm.disconnect()
        }

        await vm.load()

        XCTAssertNil(vm.status)
        XCTAssertTrue(vm.canRetry)
    }

    // MARK: - Copy

    func testProblemLines() async {
        let reconnect = "Google stopped accepting Lumina's access. Reconnect Google Drive. "
            + "If this happens every week, the Google app is still in testing mode."
        let cases: [(DriveBackupStatusDTO, String?)] = [
            (.linked(), nil),
            (.linked(needsReauth: true), reconnect),
            (.linked(lastStatus: "needs_reauth"), reconnect),
            (.linked(lastStatus: "quota"), "Your Google Drive is full, so the last backup didn't fit."),
            (.linked(lastStatus: "too_large"), "Your vault is over 4 GB, too large to back up as one file."),
            (.linked(lastStatus: "failed"), "The last backup failed. Lumina will try again."),
            (.linked(enabled: false, lastStatus: "failed"), "The last backup failed."),
            (.linked(lastStatus: "from_the_future"), nil),
            (.fixture(lastStatus: "not_connected"), nil),
        ]
        for (status, text) in cases {
            let vm = DriveBackupViewModel(client: MockDriveBackupClient(status))
            await vm.load()
            XCTAssertEqual(vm.problem, text, status.lastStatus ?? "nil")
        }
    }

    func testAFailedRunStillShowsTheGoodCopy() async {
        let vm = DriveBackupViewModel(client: MockDriveBackupClient(.linked(lastStatus: "failed")))
        await vm.load()

        XCTAssertNotNil(vm.problem)
        let size = ByteCountFormatter.string(fromByteCount: 12_400_000, countStyle: .file)
        let when = Date(timeIntervalSinceNow: -7200).formatted(.relative(presentation: .named))
        XCTAssertEqual(vm.lastBackupLine, "Last good backup \(when), \(size).")

        let fine = DriveBackupViewModel(client: MockDriveBackupClient(.linked()))
        await fine.load()
        XCTAssertEqual(fine.lastBackupLine, "Last backup \(when), \(size).")
    }

    func testARejectedTokenIsNotConnectedButCanBeManaged() async {
        let status = DriveBackupStatusDTO.linked(needsReauth: true)
        XCTAssertFalse(status.connected)
        let vm = DriveBackupViewModel(client: MockDriveBackupClient(status))
        await vm.load()

        XCTAssertTrue(vm.isLinked)
        XCTAssertEqual(vm.connectLabel, "Reconnect Google Drive")
        XCTAssertEqual(vm.problem?.hasPrefix("Google stopped accepting Lumina's access."), true)
    }

    func testDriveRefusingAWorkingTokenAlsoOffersReconnect() async {
        let vm = DriveBackupViewModel(client: MockDriveBackupClient(.linked(lastStatus: "needs_reauth")))
        await vm.load()

        XCTAssertEqual(vm.status?.connected, true)
        XCTAssertTrue(vm.isLinked)
        XCTAssertEqual(vm.connectLabel, "Reconnect Google Drive")
    }

    func testLastBackupLineEdges() async {
        let now = Date()
        XCTAssertNil(DriveBackupViewModel.lastBackupLine(.linked(lastOkAt: nil), now: now))
        // The server's clock may be a little ahead of the phone's.
        for offset in [-30.0, 20.0] {
            let status = DriveBackupStatusDTO.fixture(lastOkAt: now.addingTimeInterval(offset))
            XCTAssertEqual(DriveBackupViewModel.lastBackupLine(status, now: now), "Last backup just now.")
        }
    }
}

// MARK: - The shared Google callback

@MainActor
final class CalendarConnectCallbackTests: XCTestCase {
    private func check(_ url: String) throws {
        try CalendarConnectService.checkCallback(XCTUnwrap(URL(string: url)))
    }

    func testDriveCallback() async throws {
        try check("luminavault://oauth/google-drive?status=ok")
        XCTAssertThrowsError(
            try check("luminavault://oauth/google-drive?status=error&reason=account_mismatch"),
        ) { error in
            guard case CalendarConnectError.declined("account_mismatch") = error else {
                return XCTFail("got \(error)")
            }
        }
        XCTAssertThrowsError(try check("luminavault://oauth/google-drive")) { error in
            guard case CalendarConnectError.badRedirect = error else { return XCTFail("got \(error)") }
        }
    }

    /// Calendar and Gmail show this text as it is.
    func testCalendarAndGmailExplainADriveAccountMismatch() async {
        XCTAssertEqual(
            CalendarConnectError.declined("account_mismatch").errorDescription,
            "Lumina uses one Google account, and Google Drive backup is using a different one. "
                + "Choose the same account, or disconnect Google Drive in Settings, Privacy & Data first.",
        )
        XCTAssertEqual(
            CalendarConnectError.declined("access_denied").errorDescription,
            "Google declined the connection (access_denied).",
        )
    }
}
