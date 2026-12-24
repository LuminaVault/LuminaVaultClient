// LuminaVaultClient/LuminaVaultClientTests/SignOutViewModelTests.swift
//
// Settings → Sign out. Captures waiting to upload do not know whose they are, so
// they must not outlive the session: the next account would receive them.

import XCTest
@testable import LuminaVaultClient

@MainActor
final class SignOutViewModelTests: XCTestCase {
    private var queue: CaptureQueue!
    private var signOuts = 0

    override func setUp() async throws {
        queue = try CaptureQueue(container: CaptureQueue.makeInMemoryContainer())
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
    }

    func testTheNextPersonIsAskedAboutAIAgain() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "test.signout.\(UUID().uuidString)"))
        defaults.set(AIDataConsent.currentVersion, forKey: AIDataConsent.storageKey)

        await LocalAccountData.clear(queue: queue, defaults: defaults)

        XCTAssertEqual(defaults.integer(forKey: AIDataConsent.storageKey), 0)
    }

    private func makeSUT() -> SignOutViewModel {
        SignOutViewModel(queue: queue, signOut: { [weak self] in self?.signOuts += 1 })
    }
}
