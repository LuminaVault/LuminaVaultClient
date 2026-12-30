// LuminaVaultClient/LuminaVaultClientTests/ChatViewModelRoutingTests.swift
//
// Where a turn is answered follows the execution profile chosen in Settings,
// however the chat was opened: new, loaded from the inbox, or restored from
// this device's copy.
import LuminaVaultShared
import XCTest
@testable import LuminaVaultClient

@MainActor
final class ChatViewModelRoutingTests: XCTestCase {
    private var tempDir: URL!
    private var server: RecordingServer!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatRoutingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        server = RecordingServer()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
        try super.tearDownWithError()
    }

    // MARK: - Private

    func testPrivateNewChatIsAnsweredOnTheDevice() async throws {
        let vm = makeChat(.private)
        try await sendAndWait(vm, "hello")
        XCTAssertEqual(server.calls, [])
    }

    func testPrivateChatLoadedFromTheInboxIsAnsweredOnTheDevice() async throws {
        let vm = makeChat(.private)
        await vm.loadConversation(id: UUID())
        try await sendAndWait(vm, "hello")
        XCTAssertEqual(server.calls, [])
    }

    func testPrivateChatRestoredFromTheDeviceIsAnsweredOnTheDevice() async throws {
        for saved in [ChatViewModel.Transport.memoryGrounded, .fresh] {
            let id = UUID()
            let store = ChatHistoryStore(baseURL: tempDir)
            try await store.save(.init(
                id: id, transport: saved,
                messages: [.init(role: .user, content: "earlier"), .init(role: .assistant, content: "answer")],
                updatedAt: Date(),
            ))
            let vm = makeChat(.private, store: store)
            let restored = await vm.restore(conversationID: id)
            XCTAssertTrue(restored)
            try await sendAndWait(vm, "hello")
            XCTAssertEqual(server.calls, [], "saved as \(saved.rawValue)")
        }
    }

    func testPrivateRetryRegenerateAndEditStayOnTheDevice() async throws {
        let vm = makeChat(.private)
        await vm.loadConversation(id: UUID())
        try await sendAndWait(vm, "first")

        try vm.regenerate(XCTUnwrap(vm.messages.last))
        try await waitForAnswer(vm)
        try vm.beginEdit(XCTUnwrap(vm.messages.last { $0.role == .user }))
        try await sendAndWait(vm, "second")
        vm.retryLast()
        try await waitForAnswer(vm)

        XCTAssertEqual(server.calls, [])
    }

    func testPrivateFailsInsteadOfUsingTheServerWithoutALocalModel() async throws {
        let vm = makeChat(.private, localModel: false)
        await vm.loadConversation(id: UUID())
        vm.composer = "hello"
        vm.send()
        try await waitUntil {
            if case .failed = vm.phase {
                true
            } else {
                false
            }
        }
        XCTAssertEqual(server.calls, [])
    }

    func testAChangeInSettingsAppliesToTheNextTurnOfAnOpenChat() async throws {
        let suite = "chat-routing-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = HybridExecutionSettingsStore(defaults: defaults, keychain: KeychainService(service: suite))
        settings.profile = .quality
        settings.save(defaults: defaults, keychain: KeychainService(service: suite))
        let vm = makeChat(.balanced)
        vm.savedHybridSettings = { HybridChatSettings.saved(in: defaults) }
        try await sendAndWait(vm, "hello")
        let before = server.calls
        XCTAssertTrue(before.contains("streamReply"))

        settings.profile = .private
        settings.save(defaults: defaults, keychain: KeychainService(service: suite))
        try await sendAndWait(vm, "only for me")

        XCTAssertEqual(server.calls, before)
    }

    // MARK: - Slash commands

    func testPrivateKeepsASlashCommandOnTheDevice() async throws {
        for loaded in [false, true] {
            let vm = makeChat(.private)
            if loaded { await vm.loadConversation(id: UUID()) }
            vm.composer = "/patterns sleep"
            vm.send()
            // Anything sent by mistake goes out on a task of its own.
            try await Task.sleep(for: .milliseconds(200))

            XCTAssertEqual(vm.phase, .failed(message: HybridExecutionCoordinator.unavailableInPrivate))
            XCTAssertEqual(vm.messages.last?.content, "/patterns sleep", "what was typed is still there")
            XCTAssertEqual(server.calls, [], "loaded: \(loaded)")
            XCTAssertTrue(vm.slashSuggestions(for: "/p").isEmpty)
        }
    }

    func testOtherProfilesStillRunSlashCommands() async throws {
        for profile in [HybridExecutionProfile.balanced, .quality] {
            server = RecordingServer()
            let vm = makeChat(profile)
            XCTAssertEqual(vm.slashSuggestions(for: "/pat").map(\.name), ["patterns"])
            try await sendAndWait(vm, "/patterns sleep")
            XCTAssertEqual(server.calls, ["runSlash"], profile.rawValue)
        }
    }

    func testSwitchingToPrivateStopsSlashCommandsInAnOpenChat() async throws {
        let vm = makeChat(.quality)
        vm.savedHybridSettings = {
            HybridChatSettings(
                profile: .private, localFallbackEnabled: true, cloudFallbackEnabled: true, syncLocalConversations: true,
            )
        }
        XCTAssertTrue(vm.slashSuggestions(for: "/p").isEmpty, "before anything is sent")
        vm.composer = "/patterns sleep"
        vm.send()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(server.calls, [])
    }

    // MARK: - Other profiles

    func testQualityUsesTheServerForNewAndLoadedChats() async throws {
        for loaded in [false, true] {
            server = RecordingServer()
            let vm = makeChat(.quality)
            if loaded { await vm.loadConversation(id: UUID()) }
            try await sendAndWait(vm, "hello")
            XCTAssertTrue(server.calls.contains("streamReply"), "loaded: \(loaded)")
        }
    }

    func testBalancedUsesTheServerWhenThereIsNoLocalModel() async throws {
        let vm = makeChat(.balanced, localModel: false)
        await vm.loadConversation(id: UUID())
        try await sendAndWait(vm, "hello")
        XCTAssertTrue(server.calls.contains("streamReply"))
    }

    // MARK: - Helpers

    /// Set up the way `MainTabView.makeChatViewModel` does it.
    private func makeChat(
        _ profile: HybridExecutionProfile, store: ChatHistoryStore? = nil, localModel: Bool = true,
    ) -> ChatViewModel {
        let vm = ChatViewModel(
            conversationsClient: server,
            chatClient: server,
            memoryClient: MockMemoryClient(),
            historyStore: store,
            jobsClient: server,
            skillsClient: server,
            localExecutor: localModel ? LocalStub() : nil,
            cloudAvailable: { true },
        )
        vm.hybridProfile = profile
        vm.transport = .hybrid
        return vm
    }

    private func sendAndWait(_ vm: ChatViewModel, _ text: String) async throws {
        vm.composer = text
        vm.send()
        try await waitForAnswer(vm)
    }

    /// Job detection runs beside the turn, so give it a moment to be recorded.
    private func waitForAnswer(_ vm: ChatViewModel) async throws {
        try await waitUntil { vm.phase == .idle && vm.messages.last?.role == .assistant }
        try await Task.sleep(for: .milliseconds(100))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 250 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out")
    }
}

private struct LocalStub: LocalChatExecuting {
    let displayName = "Stub"
    let modelID = "stub"
    func isAvailable() async -> Bool { true }
    func stream(messages _: [ChatMessage]) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { $0.yield("from the device"); $0.finish() }
    }
}

/// Records every call that carries, or leads to sending, what the user typed.
/// Reading a thread is not one of them.
@MainActor
private final class RecordingServer: ConversationsClientProtocol, ChatClientProtocol, JobsClientProtocol,
    SkillsClientProtocol
{
    private(set) var calls: [String] = []

    func create(_: ConversationCreateRequest) async throws -> ConversationDTO {
        calls.append("create")
        return Self.conversation(UUID())
    }

    func list() async throws -> ConversationListResponse { ConversationListResponse(conversations: []) }
    func delete(_: UUID) async throws {}

    func get(_ id: UUID) async throws -> ConversationDetailResponse {
        func message(_ role: ConversationMessageRole, _ content: String) -> ConversationMessageDTO {
            ConversationMessageDTO(
                id: UUID(), conversationId: id, role: role, content: content,
                sourceMemoryIDs: [], parallelExecutionID: nil, createdAt: Date(),
            )
        }
        return ConversationDetailResponse(
            conversation: Self.conversation(id),
            messages: [message(.user, "earlier"), message(.assistant, "answer")],
        )
    }

    nonisolated func streamReply(
        conversationID _: UUID, request _: MessageStreamRequest,
    ) -> AsyncThrowingStream<QueryStreamEvent, any Error> {
        MainActor.assumeIsolated { calls.append("streamReply") }
        return AsyncThrowingStream { $0.yield(.token("from the server")); $0.yield(.done); $0.finish() }
    }

    func complete(_: ChatRequest) async throws -> ChatResponse {
        calls.append("complete")
        throw APIError.unauthorized
    }

    func detect(text _: String) async throws -> JobProposalDTO {
        calls.append("detectJob")
        return JobProposalDTO(isJob: false)
    }

    func create(_: JobCreateRequest) async throws -> LuminaVaultShared.SkillDTO { throw APIError.unauthorized }

    func runSlash(command _: String) async throws -> SkillRunResponse {
        calls.append("runSlash")
        let now = Date()
        return SkillRunResponse(
            id: UUID(), skillName: "pattern-detector", status: .success,
            markdown: "from the server", startedAt: now, endedAt: now,
        )
    }

    func list() async throws -> SkillListResponse { throw APIError.unauthorized }
    func patch(name _: String, body _: SkillPatchRequest) async throws -> LuminaVaultShared.SkillDTO {
        throw APIError.unauthorized
    }

    func runs(name _: String, limit _: Int?) async throws -> SkillRunsResponse { throw APIError.unauthorized }
    func run(name _: String, request _: SkillRunRequest) async throws -> SkillRunResponse { throw APIError.unauthorized
    }

    private static func conversation(_ id: UUID) -> ConversationDTO {
        ConversationDTO(id: id, title: "", spaceId: nil, createdAt: Date(), updatedAt: Date())
    }
}
