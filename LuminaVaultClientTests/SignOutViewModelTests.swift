// LuminaVaultClient/LuminaVaultClientTests/SignOutViewModelTests.swift
//
// Settings → Sign out. Leaving on purpose removes this account's waiting captures
// from the device.

import XCTest
@testable import LuminaVaultClient

@MainActor
final class SignOutViewModelTests: XCTestCase {
    private var queue: CaptureQueue!
    private var signOuts = 0
    private let session = SessionStub(UUID())

    override func setUp() async throws {
        queue = try CaptureQueue(container: CaptureQueue.makeInMemoryContainer(), account: session.account)
        signOuts = 0
    }

    func testAskingWarnsAboutCapturesThatWereNotUploaded() async throws {
        try await queue.enqueue(.textFile(body: "one"))
        try await queue.enqueue(.textFile(body: "two"))
        let sut = makeSUT()

        await sut.ask()

        XCTAssertTrue(sut.isAsking)
        XCTAssertEqual(sut.waitingCaptures, 2)
        XCTAssertTrue(sut.message.contains("2 captures"), sut.message)
        XCTAssertEqual(signOuts, 0, "asking is not signing out")
    }

    func testAskingWithNothingWaitingDoesNotWarn() async {
        let sut = makeSUT()
        await sut.ask()
        XCTAssertTrue(sut.isAsking)
        XCTAssertFalse(sut.message.contains("capture"), sut.message)
    }

    func testConfirmRemovesWaitingCapturesAndSignsOut() async throws {
        try await queue.enqueue(.textFile(body: "one"))
        let sut = makeSUT()

        await sut.confirm()

        let left = try await queue.count()
        XCTAssertEqual(left, 0)
        XCTAssertEqual(signOuts, 1)
        XCTAssertNil(session.account.last(), "nothing captured now is theirs")
    }

    func testTheNextPersonIsAskedAboutAIAgain() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "test.signout.\(UUID().uuidString)"))
        defaults.set(AIDataConsent.currentVersion, forKey: AIDataConsent.storageKey)

        await LocalAccountData.clear(queue: queue, account: session.account, defaults: defaults)

        XCTAssertEqual(defaults.integer(forKey: AIDataConsent.storageKey), 0)
    }

    private func makeSUT() -> SignOutViewModel {
        SignOutViewModel(queue: queue, account: session.account, signOut: { [weak self] in self?.signOuts += 1 })
    }
}
