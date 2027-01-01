// LuminaVaultClient/LuminaVaultClientTests/Chat/VoiceMode/ChatViewModelVoiceTests.swift
//
// HER-153 — Asserts ChatViewModel auto-speaks the assistant reply iff
// the prompt came via the mic (sendVoiceTranscript). Typed prompts
// must stay silent even when voice mode is healthy.
import LuminaVaultShared
import XCTest
@testable import LuminaVaultClient

@MainActor
final class ChatViewModelVoiceTests: XCTestCase {

    func testTypedSendDoesNotSpeak() async {
        let synth = StubSpeechSynthesizer()
        let voice = VoiceModeController(
            recognizer: StubSpeechRecognizer(available: true, authorized: true),
            synthesizer: synth,
        )
        let vm = ChatViewModel(
            conversationsClient: StreamingConversationsClient(reply: "hi"),
            chatClient: NoOpChatClient(),
            memoryClient: NoOpVoiceMemoryClient(),
            historyStore: nil,
            voice: voice,
        )

        vm.composer = "What's up?"
        vm.send()
        await waitForTurnToEnd(vm, messageCount: 2)

        XCTAssertEqual(vm.messages.last?.role, .assistant)
        XCTAssertEqual(synth.spokenTexts, [], "typed prompts must not trigger TTS")
    }

    func testVoiceSendAutoSpeaksAssistantReply() async {
        let synth = StubSpeechSynthesizer()
        let voice = VoiceModeController(
            recognizer: StubSpeechRecognizer(available: true, authorized: true),
            synthesizer: synth,
        )
        let vm = ChatViewModel(
            conversationsClient: StreamingConversationsClient(reply: "all good"),
            chatClient: NoOpChatClient(),
            memoryClient: NoOpVoiceMemoryClient(),
            historyStore: nil,
            voice: voice,
        )

        vm.sendVoiceTranscript("how are you")
        await waitForTurnToEnd(vm, messageCount: 2)

        XCTAssertEqual(vm.messages.last?.content, "all good")
        XCTAssertEqual(synth.spokenTexts, ["all good"])
    }

    func testVoiceSendFollowedByTypedSendDoesNotKeepSpeaking() async {
        let synth = StubSpeechSynthesizer()
        let voice = VoiceModeController(
            recognizer: StubSpeechRecognizer(available: true, authorized: true),
            synthesizer: synth,
        )
        let vm = ChatViewModel(
            conversationsClient: StreamingConversationsClient(reply: "first"),
            chatClient: NoOpChatClient(),
            memoryClient: NoOpVoiceMemoryClient(),
            historyStore: nil,
            voice: voice,
        )

        vm.sendVoiceTranscript("voice prompt")
        await waitForTurnToEnd(vm, messageCount: 2)
        XCTAssertEqual(synth.spokenTexts, ["first"])

        vm.composer = "typed prompt"
        vm.send()
        await waitForTurnToEnd(vm, messageCount: 4)

        XCTAssertEqual(synth.spokenTexts, ["first"], "second reply (typed) must not be spoken")
    }

    /// Waits for the reply itself: on a busy CI runner it can land seconds
    /// after the send. The view model adds the reply, speaks it and goes idle
    /// in one main-actor step, so the silent cases are settled here too.
    private func waitForTurnToEnd(
        _ vm: ChatViewModel,
        messageCount: Int,
        file: StaticString = #filePath,
        line: UInt = #line,
    ) async {
        await waitUntil("the reply to land", timeout: .seconds(30), file: file, line: line) {
            vm.phase == .idle && vm.messages.count == messageCount && vm.messages.last?.role == .assistant
        }
    }
}

// MARK: - Spies / Stubs

private final class StreamingConversationsClient: ConversationsClientProtocol, @unchecked Sendable {
    let reply: String
    init(reply: String) { self.reply = reply }

    func create(_ request: ConversationCreateRequest) async throws -> ConversationDTO {
        ConversationDTO(id: UUID(), title: "", spaceId: nil, createdAt: Date(), updatedAt: Date())
    }

    func list() async throws -> ConversationListResponse {
        ConversationListResponse(conversations: [])
    }

    func get(_ id: UUID) async throws -> ConversationDetailResponse {
        ConversationDetailResponse(
            conversation: ConversationDTO(id: id, title: "", spaceId: nil, createdAt: Date(), updatedAt: Date()),
            messages: [],
        )
    }

    func delete(_ id: UUID) async throws {}

    func streamReply(
        conversationID: UUID,
        request: MessageStreamRequest,
    ) -> AsyncThrowingStream<QueryStreamEvent, any Error> {
        let reply = reply
        return AsyncThrowingStream { continuation in
            continuation.yield(.token(reply))
            continuation.yield(.done)
            continuation.finish()
        }
    }
}

private struct NoOpChatClient: ChatClientProtocol {
    func complete(_ request: ChatRequest) async throws -> ChatResponse {
        throw APIError.unauthorized
    }
}

private struct NoOpVoiceMemoryClient: MemoryClientProtocol {
    func upsert(_ request: MemoryUpsertRequest) async throws -> MemoryUpsertResponse {
        throw APIError.unauthorized
    }

    func get(id: UUID) async throws -> MemoryDTO {
        throw APIError.unauthorized
    }

    func patch(id: UUID, _ request: MemoryPatchRequest) async throws -> MemoryDTO {
        throw APIError.unauthorized
    }

    func list(limit: Int, offset: Int) async throws -> MemoryListResponse {
        throw APIError.unauthorized
    }

    func search(_ request: MemorySearchRequest) async throws -> MemorySearchResponse {
        throw APIError.unauthorized
    }

    func delete(id: UUID) async throws {
        throw APIError.unauthorized
    }
}
