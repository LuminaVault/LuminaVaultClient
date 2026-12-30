// LuminaVaultClient/LuminaVaultClientTests/AppStateChatHistoryTests.swift
//
// Chats kept on this device belong to one account and end with its session.
import LuminaVaultShared
import XCTest
@testable import LuminaVaultClient

@MainActor
final class AppStateChatHistoryTests: XCTestCase {
    private var tempDir: URL!
    private var state: AppState!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateChatHistoryTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        tempDir = dir
        state = launch()
    }

    override func tearDownWithError() throws {
        state = nil
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    func testSignOutRemovesSavedChats() async throws {
        await state.handleAuthSuccess(.stub)
        try await state.chatHistory.save(chat("mine"))

        await state.signOut()

        try await assertSaved(nil)
    }

    func testAChatStillOnScreenCannotSaveAfterSignOut() async throws {
        await state.handleAuthSuccess(.stub)
        let onScreen = state.chatHistory

        await state.signOut()
        try await onScreen.save(chat("late"))

        try await assertSaved(nil)
    }

    func testTheNextSessionSavesAgain() async throws {
        await state.handleAuthSuccess(.stub)
        await state.signOut()
        await state.handleAuthSuccess(.stub)
        try await state.chatHistory.save(chat("back"))

        try await assertSaved("back")
    }

    func testAnotherAccountWithoutASignOutStartsEmpty() async throws {
        await state.handleAuthSuccess(.stub)
        try await state.chatHistory.save(chat("mine"))

        await launch().handleAuthSuccess(Self.otherAccount)

        try await assertSaved(nil)
    }

    func testRelaunchingAsTheSameAccountKeepsChats() async throws {
        await state.handleAuthSuccess(.stub)
        try await state.chatHistory.save(chat("mine"))

        // A cold launch starts with no user id until `getMe` answers.
        try await launch().chatHistory.claim(for: AuthResponse.stub.userId)

        try await assertSaved("mine")
    }

    func testChatsFromBeforeOwnersWereRecordedAreRemovedOnce() async throws {
        let old = ChatHistoryStore(baseURL: tempDir)
        try await old.save(chat("unknown"))

        await state.handleAuthSuccess(.stub)
        try await assertSaved(nil)

        try await state.chatHistory.save(chat("mine"))
        try await state.chatHistory.claim(for: AuthResponse.stub.userId)
        try await assertSaved("mine")
    }

    // MARK: - Helpers

    private static let otherAccount = AuthResponse(
        userId: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
        email: "other@example.com",
        accessToken: "access-token-stub",
        refreshToken: "refresh-token-stub",
        expiresIn: 3600,
        mfaRequired: nil,
        mfaChallengeId: nil,
    )

    private func launch() -> AppState {
        let dir = tempDir!
        return AppState(
            keychain: KeychainService(service: "test.chat-history.\(UUID().uuidString)"),
            makeChatHistory: { ChatHistoryStore(baseURL: dir) },
        )
    }

    private func chat(_ text: String) -> ChatHistoryStore.Snapshot {
        .init(
            id: UUID(), transport: .memoryGrounded,
            messages: [.init(role: .user, content: text)], updatedAt: Date(),
        )
    }

    /// Reads the file through a store of its own.
    private func assertSaved(_ text: String?, line: UInt = #line) async throws {
        let saved = try await ChatHistoryStore(baseURL: tempDir).loadMostRecent()
        XCTAssertEqual(saved?.messages.first?.content, text, line: line)
    }
}
