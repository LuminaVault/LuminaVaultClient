// LuminaVaultClient/LuminaVaultClientTests/PrivacyDataViewModelTests.swift
//
// Settings → Privacy & Data: an account can really be deleted from the app
// (App Review 5.1.1(v)). "Permanently delete" is drawn only while the screen is
// confirming, so that is the state it has to be enabled in.

import XCTest
@testable import LuminaVaultClient

@MainActor
final class PrivacyDataViewModelTests: XCTestCase {
    private var keychain: KeychainService!
    private var account: MockAccountClient!
    private var clearedDevice = 0

    override func setUp() async throws {
        keychain = KeychainService(service: "test.privacy.\(UUID().uuidString)", inMemory: true)
        account = MockAccountClient()
        clearedDevice = 0
    }

    override func tearDown() async throws {
        keychain.clearAll()
    }

    func testDeleteIsEnabledWhileConfirmingOnceExportedAndTyped() {
        let sut = makeSUT()
        sut.didDismissShareSheet()
        sut.beginDelete()
        XCTAssertFalse(sut.canDelete, "nothing typed yet")

        sut.deletionConfirmInput = sut.requiredConfirmationPhrase

        XCTAssertEqual(sut.deletePhase, .confirming)
        XCTAssertTrue(sut.canDelete)
    }

    func testDeleteStaysDisabledUntilTheExportSheetWasClosed() {
        let sut = makeSUT()
        sut.beginDelete()
        sut.deletionConfirmInput = sut.requiredConfirmationPhrase
        XCTAssertFalse(sut.canDelete)

        sut.didDismissShareSheet()
        XCTAssertTrue(sut.canDelete)
    }

    func testDeleteStaysDisabledForAnotherPhrase() {
        let sut = makeSUT()
        sut.didDismissShareSheet()
        sut.beginDelete()
        sut.deletionConfirmInput = "someone@else.com"
        XCTAssertFalse(sut.canDelete)
    }

    func testConfirmDeletesTheAccountClearsTheDeviceAndSignsOut() async {
        keychain.accessToken = "access"
        keychain.refreshToken = "refresh"
        let sut = makeSUT()
        readyToDelete(sut)

        await sut.confirmDelete()

        XCTAssertEqual(account.deleteCalls, 1)
        XCTAssertEqual(clearedDevice, 1)
        XCTAssertNil(keychain.accessToken)
    }

    func testAFailedDeleteKeepsTheDeviceAndCanBeTriedAgain() async {
        keychain.accessToken = "access"
        account.deleteResult = .failure(URLError(.notConnectedToInternet))
        let sut = makeSUT()
        readyToDelete(sut)

        await sut.confirmDelete()

        guard case .failed = sut.deletePhase else { return XCTFail("expected a failure, got \(sut.deletePhase)") }
        XCTAssertEqual(clearedDevice, 0)
        XCTAssertEqual(keychain.accessToken, "access")

        account.deleteResult = .success(())
        readyToDelete(sut)
        await sut.confirmDelete()
        XCTAssertEqual(account.deleteCalls, 2)
    }

    // MARK: - Helpers

    private func readyToDelete(_ sut: PrivacyDataViewModel) {
        sut.didDismissShareSheet()
        sut.beginDelete()
        sut.deletionConfirmInput = sut.requiredConfirmationPhrase
    }

    private func makeSUT() -> PrivacyDataViewModel {
        PrivacyDataViewModel(
            vaultClient: MockVaultClient(),
            accountClient: account,
            appState: AppState(keychain: keychain),
            clearDevice: { [weak self] in self?.clearedDevice += 1 },
        )
    }
}
