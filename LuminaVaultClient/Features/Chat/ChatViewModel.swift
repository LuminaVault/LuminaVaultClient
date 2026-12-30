// LuminaVaultClient/LuminaVaultClient/Features/Chat/ChatViewModel.swift
//
// HER-269 — multi-turn chat over Conversations SSE stream. Routes
// through LuminaVaultServer's `/v1/conversations/:id/messages/stream`
// endpoint which is BYO-Hermes-aware on the server side: when the user
// has a verified Hermes Gateway config, replies come from their gateway;
// otherwise from the platform default model.
//
// Lifecycle (one conversation per VM instance):
//   1. `start()` POSTs `/v1/conversations` once to obtain a conversation
//      id. Subsequent `send(_:)` calls reuse it.
//   2. `send(_:)` appends the user turn locally, then opens an SSE
//      stream to /messages/stream. Each `.token` event appends to
//      `pendingAssistant`. `.source` events populate `pendingSources`.
//      `.fallback` events surface a one-shot banner. `.done` flushes
//      `pendingAssistant` into `messages`. `.error` aborts.
//   3. `cancel()` tears down the live stream Task. UI keeps any partial
//      text already streamed.
import Algorithms
import Foundation
import OSLog

nonisolated private let log = Logger(subsystem: "com.luminavault", category: "chat")

@Observable
@MainActor
final class ChatViewModel {
    // `nonisolated`: the target builds with SWIFT_DEFAULT_ACTOR_ISOLATION =
    // MainActor, which would otherwise make this nested type @MainActor and
    // break its synthesized (nonisolated) `Decodable` conformance — which
    // `ChatHistoryStore.Snapshot` relies on when decoding from its actor.
    nonisolated struct Message: Identifiable, Equatable, Sendable, Codable {
        let id: UUID
        let role: ConversationMessageRole
        var content: String
        var sources: [QueryHitDTO]
        var parallelExecutionID: UUID?
        var imageURLs: [URL]
        var renderedMarkdown: String
        /// Cerberus transparency — the model that produced this assistant
        /// turn (from the terminal routing/usage event). `nil` for user
        /// turns and turns that predate the field.
        var modelLabel: String?
        /// How many tools the assistant invoked on this turn. Zero is a real
        /// answer — it ran without tools — and nil means unknown, which is
        /// what every turn recorded before the server persisted this says.
        var toolCallCount: Int?
        /// Muse Stage C — `proactive` when Hermie sent this on her own (a
        /// briefing, a standing task firing, a job confirmation) rather than
        /// in reply. Drives the caption above the bubble; see
        /// ``ProactiveCaption``. Snapshots written before this decode as reply.
        var origin: ConversationMessageOrigin
        /// Who sent a proactive message: a skill name or `job-<slug>`.
        var sourceLabel: String?
        /// When the message was written, where known — the wire always has it;
        /// locally streamed turns leave it nil. Only the briefing caption
        /// ("Briefing · 07:00") reads it.
        var createdAt: Date?

        init(
            id: UUID = UUID(),
            role: ConversationMessageRole,
            content: String,
            sources: [QueryHitDTO] = [],
            parallelExecutionID: UUID? = nil,
            imageURLs: [URL]? = nil,
            renderedMarkdown: String? = nil,
            modelLabel: String? = nil,
            toolCallCount: Int? = nil,
            origin: ConversationMessageOrigin = .reply,
            sourceLabel: String? = nil,
            createdAt: Date? = nil
        ) {
            self.id = id
            self.role = role
            self.content = content
            self.sources = sources
            self.parallelExecutionID = parallelExecutionID
            self.imageURLs = imageURLs ?? Self.imageURLs(role: role, content: content)
            self.renderedMarkdown = renderedMarkdown ?? Self.renderedMarkdown(role: role, content: content)
            self.modelLabel = modelLabel
            self.toolCallCount = toolCallCount
            self.origin = origin
            self.sourceLabel = sourceLabel
            self.createdAt = createdAt
        }

        /// The caption above this bubble, or nil for an ordinary reply.
        var proactiveCaption: String? {
            guard role == .assistant else { return nil }
            return ProactiveCaption.text(origin: origin, sourceLabel: sourceLabel, createdAt: createdAt)
        }

        enum CodingKeys: String, CodingKey {
            case id, role, content, sources, parallelExecutionID, imageURLs, renderedMarkdown, modelLabel, toolCallCount
            case origin, sourceLabel, createdAt
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            role = try container.decode(ConversationMessageRole.self, forKey: .role)
            content = try container.decode(String.self, forKey: .content)
            sources = try container.decodeIfPresent([QueryHitDTO].self, forKey: .sources) ?? []
            parallelExecutionID = try container.decodeIfPresent(UUID.self, forKey: .parallelExecutionID)
            imageURLs = try container.decodeIfPresent([URL].self, forKey: .imageURLs)
                ?? Self.imageURLs(role: role, content: content)
            renderedMarkdown = try container.decodeIfPresent(String.self, forKey: .renderedMarkdown)
                ?? Self.renderedMarkdown(role: role, content: content)
            modelLabel = try container.decodeIfPresent(String.self, forKey: .modelLabel)
            toolCallCount = try container.decodeIfPresent(Int.self, forKey: .toolCallCount)
            // `try?`: a snapshot written by a newer build with an origin this
            // build does not know should cost the caption, not the thread.
            origin = (try? container.decodeIfPresent(ConversationMessageOrigin.self, forKey: .origin)) ?? .reply
            sourceLabel = try container.decodeIfPresent(String.self, forKey: .sourceLabel)
            createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(role, forKey: .role)
            try container.encode(content, forKey: .content)
            try container.encode(sources, forKey: .sources)
            try container.encodeIfPresent(parallelExecutionID, forKey: .parallelExecutionID)
            try container.encode(imageURLs, forKey: .imageURLs)
            try container.encode(renderedMarkdown, forKey: .renderedMarkdown)
            try container.encodeIfPresent(modelLabel, forKey: .modelLabel)
            try container.encodeIfPresent(toolCallCount, forKey: .toolCallCount)
            if origin != .reply { try container.encode(origin, forKey: .origin) }
            try container.encodeIfPresent(sourceLabel, forKey: .sourceLabel)
            try container.encodeIfPresent(createdAt, forKey: .createdAt)
        }

        private static func renderedMarkdown(role: ConversationMessageRole, content: String) -> String {
            guard role == .assistant else { return content }
            return WikilinkParser.markdownByRenderingLinks(in: content)
        }

        private static func imageURLs(role: ConversationMessageRole, content: String) -> [URL] {
            guard role == .assistant else { return [] }
            let ns = content as NSString
            var urls: [URL] = []
            func scan(_ pattern: String, group: Int) {
                guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                    return
                }
                for match in regex.matches(in: content, range: NSRange(location: 0, length: ns.length))
                    where match.numberOfRanges > group
                {
                    if let url = URL(string: ns.substring(with: match.range(at: group))) {
                        urls.append(url)
                    }
                }
            }
            scan(#"!\[[^\]]*\]\((https?://[^\s)]+)\)"#, group: 1)
            scan(#"(?<!\()(https?://[^\s)]+\.(?:png|jpe?g|gif|webp))"#, group: 1)
            return urls.uniqued(on: \.absoluteString)
        }
    }

    enum Phase: Equatable, Sendable {
        case idle
        case starting
        case streaming
        /// The turn escalated to a Hermes agent run: the chat stream has
        /// closed and the answer is arriving on the run's feed. Still a busy
        /// state, so the composer stays disabled and stop stays live.
        case delegated
        case failed(message: String)
    }

    /// HER-107 — mode toggle on the chat toolbar.
    /// - `.memoryGrounded` (🧠) — SSE stream against
    ///   `/v1/conversations/:id/messages/stream`. Source chips, live
    ///   tokens, mascot pulses on each token.
    /// - `.fresh` (☁️) — one-shot `/v1/chat/completions`. No memory
    ///   retrieval, no streaming, single bubble lands when reply
    ///   arrives.
    nonisolated enum Transport: String, Sendable, Equatable, CaseIterable, Codable {
        case memoryGrounded = "memory_grounded"
        case fresh
        case hybrid
    }

    // MARK: - Observable state

    var phase: Phase = .idle {
        didSet { refreshPendingTurnFlag() }
    }

    /// Whether the transcript should show a pending assistant row.
    ///
    /// Derived from `phase` + `pendingAssistant`, but stored and only written
    /// when the answer actually changes. `ChatView`'s body reads *this*, not
    /// `pendingAssistant` — Observation notifies on every write, so reading
    /// the buffer directly re-invalidated the whole screen on every arriving
    /// SSE token, which is the same defect the typewriter fix addressed one
    /// layer down.
    private(set) var hasPendingTurn = false
    /// Recovery CTAs from structured API errors (e.g. BYOK missing keys,
    /// or a free user's exhausted daily allowance).
    var recoveryActions: [ChatRecoveryAction] = []
    /// Seconds until the allowance that failed this turn resets, when the
    /// server said so. Only `free_lane_exhausted` carries it today.
    var recoveryRetryAfterSeconds: Int?
    var onOpenIntelligenceSettings: (() -> Void)?
    var messages: [Message] = []
    /// Live token buffer for the in-flight assistant turn. Empty when no
    /// stream is active. This is the *authoritative* received-so-far text;
    /// the view renders `displayedAssistant`, not this.
    var pendingAssistant: String = ""
    /// Typewriter reveal buffer. Lags `pendingAssistant` and catches up on a
    /// timer so the answer types in progressively — even when a non-streaming
    /// provider (e.g. managed-brain Gemini) delivers the whole reply in one
    /// `.summary` event. Rendered by `PendingAssistantRow`.
    var displayedAssistant: String = ""
    /// `displayedAssistant` split into a committed markdown prefix and the
    /// block still being written. Tracks the *revealed* text, not the
    /// authoritative buffer, so it stays in step with what the user can see.
    private(set) var streamingMarkdown = StreamingMarkdownBuffer()
    /// `streamingMarkdown.committed` with wikilinks already rewritten. Cached
    /// per block boundary — single-digit recomputes per answer, rather than
    /// once per 62Hz reveal tick.
    private(set) var streamingCommittedMarkdown: String = ""
    var pendingSources: [QueryHitDTO] = []
    /// One-shot banner emitted by a `.fallback` SSE event (e.g. xAI
    /// credit exhaustion → fallback model). Cleared on next `send()`.
    var fallbackNotice: ProviderFallbackNoticeDTO?
    /// Prompt-free Cerberus route and terminal usage metadata for the live turn.
    var routingEvent: RouterRoutingEventDTO?
    var routeUsage: RouterUsageDTO?
    /// Explicit per-turn orchestration. Off by default to avoid surprising
    /// multi-provider spend; Auto uses the server task classifier.
    var multiModelEnabled = false
    var multiModelStrategy: ParallelStrategyDTO = .auto
    var parallelExecution: ParallelChatExecution?

    /// The draft message and its staged references, on their own observable
    /// object so a keystroke cannot dirty the object that owns `messages`.
    /// `let`, so this reference never changes and the parent's observation
    /// never fires for it — only `ChatComposerModel`'s own observers do.
    let composerModel = ChatComposerModel()

    /// Forwards to ``composerModel``. Computed, so reading it registers a
    /// dependency on the composer's observation scope rather than this
    /// object's — which is the entire point of the split.
    var composer: String {
        get { composerModel.text }
        set { composerModel.text = newValue }
    }

    /// Muse Stage B — what Hermie is doing, for the chat header: status
    /// copy, avatar art and the working ring. Derived on read from the
    /// phase, the run trail, focus and the celebration window; see
    /// `MuseChatState.derive(_:)`, which is pure and unit-tested.
    var museState: MuseChatState {
        MuseChatState.derive(museStateInputs)
    }

    /// Everything `museState` depends on, in one place so tests can check
    /// the wiring and the mapping separately.
    var museStateInputs: MuseChatState.Inputs {
        let follower = phase == .delegated ? runFollower : nil
        return MuseChatState.Inputs(
            phase: phase,
            hasFirstToken: follower.map(\.hasAnswer) ?? hasFirstToken,
            lastTrailItem: follower?.trail.last,
            isAwaitingApproval: follower?.pendingApproval != nil,
            isComposerFocused: isComposerFocused,
            isRecordingVoice: voice.isRecording,
            isCelebrating: isCelebrating
        )
    }

    /// HER-107 — drives `HermieMascotView`. Follows `museState`: thinking
    /// while a turn is open, happy for the celebration after it lands.
    var mascotState: HermieMascotState { museState.mascotState }

    /// Mirrors the composer's focus, pushed in by `ChatView` (which owns the
    /// `@FocusState`). Focused and idle reads as "is listening".
    var isComposerFocused = false

    /// Inside the 1.2s window after a completed turn. Only `celebrate()`
    /// sets it; its own timer or the next turn clears it.
    private(set) var isCelebrating = false

    /// At least one token of the in-flight answer has landed on the chat
    /// stream. Stored and written only on change, like `hasPendingTurn`, so
    /// the header does not re-render per token.
    private(set) var hasFirstToken = false
    /// HER-107 — active transport. Defaults to memory-grounded (the
    /// HER-269 SSE path); user toggles via the toolbar.
    var transport: Transport = .memoryGrounded
    var hybridProfile: HybridExecutionProfile = .balanced
    var hybridLocalFallbackEnabled = true
    var hybridCloudFallbackEnabled = true
    var syncLocalConversations = true
    /// Reads the choices saved in Settings. Asked again for every turn,
    /// because this chat can outlive a change made there.
    @ObservationIgnored var savedHybridSettings: (() -> HybridChatSettings)?
    private var isPrivate: Bool { hybridProfile == .private }
    private(set) var executionLabel: String?

    /// Chat preferences (server-backed `autoExpandThinking`/`sendOnReturn` +
    /// device-local `hapticsEnabled`), pushed in by `ThinkWithLuminaView` after
    /// fetching `/v1/me/chat-preferences`.
    /// Expands the live pre-token thinking state. The stream currently has no
    /// separate model-reasoning payload, so only truthful activity copy is
    /// shown rather than synthesizing hidden reasoning.
    var autoExpandThinking = true
    /// When true the composer's Return key sends; when false Return inserts a
    /// newline (send via the button).
    var sendOnReturn = false
    /// Device-local haptic feedback on send.
    var hapticsEnabled = true
    /// SwiftUI observes these counters through `.sensoryFeedback`, keeping
    /// UIKit feedback generators out of the view model and making the gating
    /// behavior testable.
    private(set) var sendHapticTrigger = 0
    private(set) var completionHapticTrigger = 0
    /// Bumped on every accepted `send()`, unlike `sendHapticTrigger` which is
    /// gated on `hapticsEnabled`. The transcript keys its "always scroll to my
    /// own turn" exception off this, so the behaviour doesn't quietly change
    /// when the user turns haptics off.
    private(set) var sentTurnTrigger = 0
    /// Last message the transcript had scrolled to. Persisted in the snapshot
    /// so reopening a thread lands where the user left it rather than at the
    /// bottom of a conversation they were reading the middle of.
    ///
    /// `@ObservationIgnored`: the transcript writes this on every scroll
    /// settle, and nothing renders from it — observing it would invalidate a
    /// body per scroll event for no reason.
    @ObservationIgnored var lastReadMessageID: UUID?
    /// The one transient-notice slot for the whole chat surface.
    ///
    /// There used to be five separate `String?` properties — save-to-memory,
    /// job created, reminder set, voice error, attachment error — each with
    /// its own decay task, each stacked as another conditional row above the
    /// composer, and each shoving the composer down while the user was typing.
    /// One slot means a later notice replaces an earlier one instead of
    /// queueing below it, and the surface can overlay rather than push.
    private(set) var toast: ChatToast?

    /// Voice errors keep their own decay on `VoiceModeController`, so they are
    /// merged in here rather than copied into the slot — copying would leave
    /// two timers racing to clear the same message.
    var activeToast: ChatToast? {
        if let voiceError = voice.errorMessage {
            return ChatToast(kind: .warning, text: voiceError)
        }
        return toast
    }

    /// Lumina Jobs P3 — when the last user message reads as a recurring-job
    /// request, the server classifier returns a proposal and the chat shows a
    /// "Create Job" card. Cleared on confirm/dismiss/next send.
    var jobProposal: JobProposalDTO?
    /// HER-55 — when the last user message reads as a "remind me…" request,
    /// the server classifier returns a proposal and the chat shows a
    /// "Set a reminder?" card. Cleared on confirm/dismiss/next send.
    var reminderProposal: ReminderProposalDTO?
    /// Turn each proposal card is pinned beneath. Proposal cards live *in* the
    /// transcript now, after the turn that produced them, rather than stacking
    /// above the composer where they pushed it around mid-typing. `nil` while
    /// the transcript is empty, in which case the card renders at the end.
    private(set) var jobProposalAnchorID: UUID?
    private(set) var reminderProposalAnchorID: UUID?
    /// Client-extracted file staged for the next send. There is no
    /// per-message attachment contract on the server, so the extracted
    /// text is prepended into the outgoing message `content` (see
    /// `wireText`) and the file is cleared once sent.
    /// Phase 2 — multiple context references ride into the next `send()`.
    /// Each is a file, vault note, photo, or link whose extracted text is
    /// inlined into the turn (no server attachment contract exists).
    /// Forwards to ``composerModel`` for the same reason ``composer`` does.
    var stagedReferences: [StagedAttachment] {
        get { composerModel.stagedReferences }
        set { composerModel.stagedReferences = newValue }
    }

    struct StagedAttachment: Equatable, Sendable, Identifiable {
        let id = UUID()
        let name: String
        let text: String

        init(name: String, text: String) {
            self.name = name
            self.text = text
        }
    }

    private let conversationsClient: any ConversationsClientProtocol
    private let chatClient: any ChatClientProtocol
    private let memoryClient: any MemoryClientProtocol
    private let historyStore: ChatHistoryStore?
    private let localExecutor: (any LocalChatExecuting)?
    private let localMemorySync: LocalMemorySyncService?
    private let cloudAvailable: @MainActor @Sendable () -> Bool
    /// Lumina Jobs P3 — optional; when wired, each user turn is classified for
    /// recurring-job intent and a proposal card may surface.
    private let jobsClient: (any JobsClientProtocol)?
    /// HER-55 — optional; when wired, each user turn is classified for
    /// reminder intent and a "Set a reminder?" card may surface.
    private let remindersClient: (any RemindersClientProtocol)?
    private let llmPreferencesClient: (any LLMPreferencesClientProtocol)?
    /// Chat slash commands. Optional: nil keeps `/text` an ordinary chat turn,
    /// which is what previews and the focused initializers get.
    private let skillsClient: (any SkillsClientProtocol)?
    /// Built-ins plus the user's enabled skills, for the composer's
    /// suggestion list. Built-ins until `loadSlashCommandsIfNeeded()` runs.
    private(set) var slashCommands: [SlashSuggestion] = SlashCommandCatalog.builtIns
    @ObservationIgnored private var slashCommandsLoaded = false
    /// HER-153 — owns the hold-to-talk recording state and Lumina's
    /// spoken-reply pipeline. Lazily wired through the init chain so
    /// existing call sites and previews don't need to know about it.
    let voice: VoiceModeController
    /// HER-153 — set true when the user's prompt came from the mic
    /// (`sendVoiceTranscript`). On `.done`, the assistant reply is
    /// auto-spoken iff this flag is set. Reset after each finalize.
    private var lastInputWasVoice = false
    /// Last user turn content, retained so `retryLast()` can re-send after
    /// a failure (e.g. a timed-out stream) without the user retyping.
    private var lastSentContent: String?
    private(set) var conversationID: UUID?
    private var streamTask: Task<Void, Never>?
    /// Drives the `displayedAssistant` typewriter reveal. Self-clears when it
    /// catches up so it never idle-spins.
    private var typewriterTask: Task<Void, Never>?
    /// End of the revealed prefix inside `pendingAssistant`, carried forward
    /// across ticks so the reveal never re-walks the string from `startIndex`.
    /// `nil` means "start from the beginning"; it is reset by
    /// `clearPendingAssistant()` / `replacePendingAssistant(_:)`, the only two
    /// paths that replace the buffer rather than append to it.
    @ObservationIgnored private var revealCursor: String.Index?
    private var mascotDecayTask: Task<Void, Never>?
    private var toastDecayTask: Task<Void, Never>?
    private var persistTask: Task<Void, Never>?

    /// Where a failed send is recorded off-device. `LoggerTelemetry` by
    /// default; the app injects `AnalyticsTelemetry` (PostHog + Sentry).
    private let telemetry: any TelemetryProtocol

    init(
        conversationsClient: any ConversationsClientProtocol,
        chatClient: any ChatClientProtocol,
        memoryClient: any MemoryClientProtocol,
        historyStore: ChatHistoryStore? = nil,
        voice: VoiceModeController = VoiceModeController(),
        jobsClient: (any JobsClientProtocol)? = nil,
        remindersClient: (any RemindersClientProtocol)? = nil,
        llmPreferencesClient: (any LLMPreferencesClientProtocol)? = nil,
        skillsClient: (any SkillsClientProtocol)? = nil,
        localExecutor: (any LocalChatExecuting)? = nil,
        localMemorySync: LocalMemorySyncService? = nil,
        /// Follows an escalated turn's agent run. Optional so the focused
        /// initializers and tests need no Hermes stack; nil means a turn can
        /// still escalate server-side but this build will not follow it, so
        /// the answer lands on reload rather than live.
        runsClient: (any HermesRunsClientProtocol)? = nil,
        /// Answers the confirm cards of app changes the assistant asks about.
        /// Nil leaves the cards unanswerable, which only tests rely on.
        assistantActionsClient: (any AssistantActionsClientProtocol)? = nil,
        telemetry: any TelemetryProtocol = LoggerTelemetry(),
        /// Muse Stage D — builds the lock-screen Live Activity for each
        /// escalated turn. Tests pass `{ nil }` or a recorder.
        makeRunLiveActivity: @escaping @MainActor () -> (any AgentRunLiveActivityControlling)? = {
            AgentRunLiveActivity()
        },
        cloudAvailable: @escaping @MainActor @Sendable () -> Bool = { true }
    ) {
        self.makeRunLiveActivity = makeRunLiveActivity
        self.assistantActions = ChatAssistantActions(client: assistantActionsClient)
        self.conversationsClient = conversationsClient
        self.chatClient = chatClient
        self.memoryClient = memoryClient
        self.historyStore = historyStore
        self.jobsClient = jobsClient
        self.remindersClient = remindersClient
        self.llmPreferencesClient = llmPreferencesClient
        self.skillsClient = skillsClient
        self.localExecutor = localExecutor
        self.localMemorySync = localMemorySync
        self.runsClient = runsClient
        self.cloudAvailable = cloudAvailable
        self.telemetry = telemetry
        self.voice = voice
        self.voice.onFinalTranscript = { [weak self] transcript in
            self?.sendVoiceTranscript(transcript)
        }
    }

    /// Back-compat overload for callers that only need memory-grounded
    /// behavior. The `.fresh` transport will throw if invoked through
    /// this initializer because no chat client was supplied. Save-to-
    /// memory is also disabled (throws on call). No history persistence.
    convenience init(client: any ConversationsClientProtocol) {
        self.init(
            conversationsClient: client,
            chatClient: NoChatClient(),
            memoryClient: NoMemoryClient(),
            historyStore: nil
        )
    }

    /// Busy in a way that should keep the composer closed. Covers the
    /// delegated window too: the chat stream has ended there, but the turn
    /// has not — its answer is still arriving on the run feed.
    /// Starts following the run that is answering this turn.
    private func startFollowingRun(_ ref: ChatHermesRunRefDTO) {
        guard let runsClient else {
            // No Hermes stack in this build. The server still ran the turn and
            // persisted the answer, so it appears on the next load — better
            // than pretending the turn failed.
            return
        }
        dropFollower()
        let follower = ChatRunFollower(
            client: runsClient,
            runID: ref.runID,
            sessionID: ref.sessionID,
            conversationID: conversationID,
            title: messages.last(where: { $0.role == .user })?.content,
            liveActivity: makeRunLiveActivity()
        )
        runFollower = follower
        phase = .delegated
        // The shell says so while the user is on another tab.
        shellActivity?.begin(ref.runID)
        runFollowTask = Task { [weak self] in
            await follower.follow(after: ref.afterSeq)
            guard let self, self.runFollower === follower else { return }
            self.settleDelegatedTurn(follower)
        }
    }

    /// Turns the finished run into an ordinary assistant turn, so the
    /// transcript reads the same whether or not the turn escalated.
    private func settleDelegatedTurn(_ follower: ChatRunFollower) {
        shellActivity?.end(follower.runID)
        let answer = follower.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !answer.isEmpty {
            replacePendingAssistant(with: answer)
            drainTypewriterNow()
            finalizeAssistantTurn(toolCallCount: follower.toolCallCount)
        }
        if case let .failed(message) = follower.phase {
            phase = .failed(message: message)
        } else {
            phase = .idle
            celebrate()
        }
    }

    /// Answers a tool waiting on the user.
    func respondToApproval(_ choice: HermesApprovalChoice) async {
        await runFollower?.respond(choice)
    }

    /// Stops an escalated turn and settles whatever it produced.
    func stopDelegatedRun() async {
        guard let follower = runFollower else { return }
        runFollowTask?.cancel()
        await follower.stop()
        settleDelegatedTurn(follower)
    }

    var isStreaming: Bool {
        phase == .streaming || phase == .delegated
    }

    /// The shell's registry of runs still working. Set by the host view,
    /// which is where the environment lives; nil in previews and tests that
    /// do not care.
    var shellActivity: ShellActivity?

    /// Stops following the current run, if any, and stops reporting it.
    ///
    /// Cancelling the follow task alone is not enough: the task then never
    /// reaches `settleDelegatedTurn`, so nothing would deregister the run and
    /// the shell would claim an agent was working for the rest of the session.
    private func dropFollower() {
        runFollowTask?.cancel()
        runFollowTask = nil
        if let follower = runFollower {
            shellActivity?.end(follower.runID)
        }
        runFollower = nil
    }

    /// What the assistant did in the app on each turn of this thread.
    let assistantActions: ChatAssistantActions
    private let runsClient: (any HermesRunsClientProtocol)?
    private let makeRunLiveActivity: @MainActor () -> (any AgentRunLiveActivityControlling)?
    /// Live agent run for the turn in flight, when one escalated.
    private(set) var runFollower: ChatRunFollower?
    private var runFollowTask: Task<Void, Never>?

    /// The trail of what the agent did this turn. Empty on an ordinary turn.
    var toolTrail: [HermesRunTrailItem] { runFollower?.trail ?? [] }
    /// The run's answer as it streams, for the live bubble.
    var delegatedAnswer: String { runFollower?.answer ?? "" }
    /// The tool decision the run is blocked on, if any.
    var pendingApproval: HermesRunTrailItem? { runFollower?.pendingApproval }
    /// Scopes the artifact strip to this turn. Artifacts are keyed by Hermes
    /// session rather than conversation.
    var runSessionID: String? { runFollower?.sessionID }

    var canSend: Bool {
        composerModel.hasContent && canAcceptSend
    }

    /// The half of `canSend` that does not depend on the draft. Views that
    /// must not re-render on every keystroke read this instead.
    var canAcceptSend: Bool {
        !isStreaming && phase != .starting
    }

    /// Stage a client-extracted reference (file / vault note / link). Its
    /// text rides into the next `send()` as a context block prepended to the
    /// user's turn.
    func attach(name: String, text: String) {
        stagedReferences.append(StagedAttachment(name: name, text: text))
    }

    func removeReference(_ reference: StagedAttachment) {
        stagedReferences.removeAll { $0.id == reference.id }
    }

    /// Clears all staged references.
    func clearAttachment() {
        stagedReferences.removeAll()
    }

    /// Lazy conversation create. Called once on first memory-grounded
    /// send. `.fresh` transport never calls this — it doesn't persist a
    /// server-side conversation.
    private func ensureConversation() async throws -> UUID {
        if let id = conversationID {
            return id
        }
        phase = .starting
        let dto = try await conversationsClient.create(ConversationCreateRequest())
        conversationID = dto.id
        return dto.id
    }

    func send() {
        let trimmed = composer.trimmingCharacters(in: .whitespacesAndNewlines)
        let references = stagedReferences
        guard !trimmed.isEmpty || !references.isEmpty, !isStreaming, phase != .starting else { return }
        applySavedHybridSettings()

        // Edit-and-resend: the transcript is trimmed back to the turn being
        // edited only now, at send time, so abandoning an edit leaves the
        // conversation intact.
        if let editingID = composerModel.editingMessageID,
           let index = messages.firstIndex(where: { $0.id == editingID })
        {
            trim(from: index)
        }

        if hapticsEnabled {
            sendHapticTrigger += 1
        }
        sentTurnTrigger += 1
        composerModel.clear()

        // The bubble shows just the user's text (+ compact reference markers);
        // the wire content carries the full extracted references so the model
        // can reason over them.
        let displayContent = Self.displayText(typed: trimmed, references: references)
        let wireContent = Self.wireText(typed: trimmed, references: references)

        lastSentContent = wireContent
        fallbackNotice = nil
        recoveryActions = []
        recoveryRetryAfterSeconds = nil
        routingEvent = nil
        routeUsage = nil
        parallelExecution = nil
        cancelCelebration()

        let userMessage = Message(role: .user, content: displayContent)
        messages.append(userMessage)
        schedulePersist()

        // `/command …` goes to the skills endpoint, not the model. Only with
        // nothing staged: references only make sense to the chat model.
        if skillsClient != nil, references.isEmpty, SlashCommandCatalog.isCommand(trimmed) {
            jobProposal = nil
            reminderProposal = nil
            streamTask?.cancel()
            // Skills run on the server, so in Private the command stays here.
            guard !isPrivate else {
                phase = .failed(message: HybridExecutionCoordinator.unavailableInPrivate)
                return
            }
            streamTask = Task { [weak self] in
                await self?.runSlashCommand(trimmed)
            }
            return
        }

        // Jobs P3 — classify the turn for recurring-job intent in the
        // background; never blocks the chat stream.
        jobProposal = nil
        jobProposalAnchorID = nil
        let allowsCloudSideEffects = !isPrivate
        if allowsCloudSideEffects, jobsClient != nil, !trimmed.isEmpty {
            let probe = trimmed
            Task { [weak self] in await self?.detectJob(probe) }
        }

        // HER-55 — classify the turn for reminder intent in the background;
        // never blocks the chat stream.
        reminderProposal = nil
        reminderProposalAnchorID = nil
        if allowsCloudSideEffects, remindersClient != nil, !trimmed.isEmpty {
            let probe = trimmed
            Task { [weak self] in await self?.detectReminder(probe) }
        }

        streamTask?.cancel()
        streamTask = Task { [weak self] in
            await self?.runSend(content: wireContent)
        }
    }

    // MARK: - Slash commands

    /// Fetches the user's skills once, so the suggestion list can offer them
    /// next to the built-ins. Failure keeps the built-ins: typing a skill
    /// name by hand still works, the server resolves it.
    func loadSlashCommandsIfNeeded() async {
        guard let skillsClient, !slashCommandsLoaded else { return }
        slashCommandsLoaded = true
        guard let list = try? await skillsClient.list() else {
            slashCommandsLoaded = false
            return
        }
        slashCommands = SlashCommandCatalog.builtIns + SlashCommandCatalog.suggestions(from: list.skills)
    }

    /// Suggestions for the current draft; empty unless it is a bare `/word`.
    func slashSuggestions(for draft: String) -> [SlashSuggestion] {
        // The saved profile, because this chat takes it over only on a send.
        let profile = savedHybridSettings?().profile ?? hybridProfile
        guard skillsClient != nil, profile != .private else { return [] }
        return SlashCommandCatalog.matches(for: draft, in: slashCommands)
    }

    /// Runs a slash command and appends its markdown as Hermie's reply.
    /// Local to the device, like the standing-task confirmation: the server
    /// does not write skill output into the conversation.
    private func runSlashCommand(_ command: String) async {
        phase = .streaming
        clearPendingAssistant()
        pendingSources = []
        do {
            let response = try await skillsClient?.runSlash(command: command)
            guard let response else { phase = .idle; return }
            messages.append(Message(
                role: .assistant,
                content: response.markdown,
                sourceLabel: "/\(response.skillName)",
                createdAt: Date()
            ))
            phase = .idle
            schedulePersist()
        } catch is CancellationError {
            phase = .idle
        } catch {
            let message = (error as? APIError)?.errorDescription ?? error.localizedDescription
            phase = .failed(message: message)
            telemetry.track("chat_slash_failed")
        }
    }

    // MARK: - Jobs (P3)

    private func detectJob(_ text: String) async {
        guard let jobsClient else { return }
        guard let proposal = try? await jobsClient.detect(text: text), proposal.isJob else { return }
        jobProposal = proposal
        jobProposalAnchorID = messages.last?.id
    }

    /// The card's Confirm action. The work is `createProposedJob()`; this
    /// only gives the button a synchronous entry point.
    func confirmJob() {
        Task { [weak self] in await self?.createProposedJob() }
    }

    /// Create the proposed job, clear the card, and — once `POST /v1/jobs`
    /// succeeds — have Hermie say so in the transcript (Muse contract,
    /// "Standing-task card"): "Got it — I'll watch X and ping you when Y",
    /// captioned "Standing task". Nothing is appended on failure; a warning
    /// toast says the job was not made.
    func createProposedJob() async {
        guard let jobsClient, let proposal = jobProposal,
              let cron = proposal.cron, let spec = proposal.spec
        else { jobProposal = nil; jobProposalAnchorID = nil; return }
        let request = JobCreateRequest(
            title: proposal.title ?? "Job",
            cron: cron,
            domain: proposal.domain,
            spec: spec,
            spaceId: nil,
            // The job links back to the chat it was proposed in.
            conversationId: conversationID
        )
        jobProposal = nil
        jobProposalAnchorID = nil
        do {
            _ = try await jobsClient.create(request)
        } catch is CancellationError {
            return
        } catch {
            showToast(.warning, "Couldn't create that standing task. Try again.")
            return
        }
        // Local only: the server has no endpoint for a client-authored agent
        // turn, so this lives in the on-device snapshot and is gone when the
        // thread is reopened from the server.
        messages.append(Message(
            role: .assistant,
            content: StandingTaskConfirmation.text(
                title: proposal.title,
                spec: proposal.spec,
                scheduleHuman: proposal.scheduleHuman
            ),
            origin: .proactive,
            sourceLabel: StandingTaskConfirmation.sourceLabel(title: proposal.title),
            createdAt: Date()
        ))
        schedulePersist()
    }

    func dismissJob() {
        jobProposal = nil
        jobProposalAnchorID = nil
    }

    // MARK: - Reminders (HER-55)

    private func detectReminder(_ text: String) async {
        guard let remindersClient else { return }
        guard let proposal = try? await remindersClient.detect(text: text),
              proposal.isReminder, proposal.fireAt != nil
        else { return }
        reminderProposal = proposal
        reminderProposalAnchorID = messages.last?.id
    }

    /// Create the proposed reminder, then clear the card and show a toast.
    func confirmReminder() {
        guard let remindersClient, let proposal = reminderProposal,
              let fireAt = proposal.fireAt
        else { reminderProposal = nil; return }
        let request = ReminderCreateRequest(
            title: proposal.title ?? "Reminder",
            body: proposal.body ?? "",
            fireAt: fireAt,
            recurrenceCron: proposal.recurrenceCron
        )
        reminderProposal = nil
        reminderProposalAnchorID = nil
        Task { [weak self] in
            guard let self else { return }
            if (try? await remindersClient.create(request)) != nil {
                self.showToast(.success, "Reminder set — find it in the Reminders tab.")
            }
        }
    }

    func dismissReminder() {
        reminderProposal = nil
        reminderProposalAnchorID = nil
    }

    /// User-visible bubble text: their typed message, with a compact
    /// "📎 name" marker when a file is attached (the bulky extracted text
    /// is never shown in the bubble). Internal (not private) so it can be
    /// unit-tested directly.
    static func displayText(typed: String, attachment: StagedAttachment?) -> String {
        guard let attachment else { return typed }
        let marker = "📎 \(attachment.name)"
        return typed.isEmpty ? marker : "\(marker)\n\(typed)"
    }

    /// Multi-reference bubble text: one compact marker per reference.
    static func displayText(typed: String, references: [StagedAttachment]) -> String {
        guard !references.isEmpty else { return typed }
        let markers = references.map { "📎 \($0.name)" }.joined(separator: "\n")
        return typed.isEmpty ? markers : "\(markers)\n\(typed)"
    }

    /// Multi-reference wire content: each reference in its own fenced block,
    /// followed by the user's message.
    static func wireText(typed: String, references: [StagedAttachment]) -> String {
        guard !references.isEmpty else { return typed }
        let blocks = references.map { ref in
            """
            [Attached: \(ref.name)]
            \"\"\"
            \(ref.text)
            \"\"\"
            """
        }.joined(separator: "\n\n")
        return typed.isEmpty
            ? "\(blocks)\n\nPlease use the attached context."
            : "\(blocks)\n\n\(typed)"
    }

    /// Outgoing wire content: the extracted file wrapped in a fenced
    /// block, followed by the user's message. No server attachment
    /// contract exists, so the file rides inside `content`. Internal (not
    /// private) so it can be unit-tested directly.
    static func wireText(typed: String, attachment: StagedAttachment?) -> String {
        guard let attachment else { return typed }
        let block = """
        [Attached file: \(attachment.name)]
        \"\"\"
        \(attachment.text)
        \"\"\"
        """
        return typed.isEmpty
            ? "\(block)\n\nPlease use the attached file."
            : "\(block)\n\n\(typed)"
    }

    /// Re-run the last user turn after a failure (e.g. a timed-out stream).
    /// The user bubble is already in `messages`, so we only restart the
    /// send pipeline — no duplicate user message is appended.
    func retryLast() {
        guard let content = lastSentContent, !isStreaming, phase != .starting else { return }
        applySavedHybridSettings()
        fallbackNotice = nil
        routingEvent = nil
        routeUsage = nil
        cancelCelebration()
        streamTask?.cancel()
        streamTask = Task { [weak self] in
            await self?.runSend(content: content)
        }
    }

    /// Whether the live turn can be re-run on a stronger forced model.
    var canEscalateToStrongerModel: Bool {
        lastSentContent != nil
            && !isPrivate
            && !isStreaming
            && phase != .starting
            && routingEvent != nil
            && routingEvent?.profileName != "BYO Hermes"
    }

    /// Opens a fresh conversation locked to a max-tier model and resends the
    /// last user turn — the server-side "Ask another model" force-route path.
    func escalateToStrongerModel() {
        applySavedHybridSettings()
        guard let content = lastSentContent, canEscalateToStrongerModel else { return }
        fallbackNotice = nil
        routingEvent = nil
        routeUsage = nil
        cancelCelebration()
        streamTask?.cancel()
        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                let dto = try await conversationsClient.create(ConversationCreateRequest(
                    title: "Stronger model retry",
                    routeOverride: Self.strongerModelRoute
                ))
                conversationID = dto.id
                await runSend(content: content)
            } catch {
                phase = .idle
                cancelCelebration()
                fallbackNotice = nil
                // Surface via the last-error path used by stream failures.
                phase = .failed(message: "Couldn't escalate: \(friendlyError(error))")
            }
        }
    }

    /// Conservative max-tier lock for escalate. Prefer Anthropic Opus; fall
    /// back to OpenAI o3 if the catalog ever drops that id.
    private static var strongerModelRoute: RouterModelRouteDTO {
        if LLMModelCatalog.models(for: .anthropic).contains(where: { $0.id == "claude-opus-4-1" }) {
            return RouterModelRouteDTO(provider: .anthropic, model: "claude-opus-4-1")
        }
        if let o3 = LLMModelCatalog.models(for: .openai).first(where: { $0.tier == .max }) {
            return RouterModelRouteDTO(provider: .openai, model: o3.id)
        }
        return RouterModelRouteDTO(provider: .anthropic, model: "claude-opus-4-1")
    }

    /// Maps transport errors to user-facing copy. `URLError.timedOut`
    /// (often a cold managed-brain that hasn't emitted its first SSE byte)
    /// gets a friendlier, retry-oriented message instead of Foundation's
    /// "The request timed out."
    private func friendlyError(_ error: Error) -> String {
        if let urlError = error as? URLError, urlError.code == .timedOut {
            return "Lumina took too long to respond. Tap Retry."
        }
        if let apiError = error as? APIError {
            // A raw Hummingbird `HTTPError` carries a message but no `code`.
            // Prefix the status so a screenshot of the banner says which
            // layer refused, not just what it said. Coded envelopes
            // (`byok_keys_required`, …) keep their own wording.
            if let status = apiError.httpStatusCode,
               let structured = apiError.structuredError,
               structured.code.isEmpty {
                return "Server rejected the request (\(status)): \(structured.message)"
            }
            return apiError.userFacingMessage
        }
        return error.localizedDescription
    }

    private func failSend(with error: Error) {
        // SwiftUI / refresh cancel must never land as "cancelled" in the composer.
        guard !error.isBenignCancellation else {
            phase = .idle
            return
        }
        recoveryActions = (error as? APIError)?.chatRecoveryActions ?? []
        recoveryRetryAfterSeconds = (error as? APIError)?.structuredError?.retryAfterSeconds
        phase = .failed(message: friendlyError(error))
        recordFailedSend(error)
    }

    /// Off-device record of a failed send. Properties are shape only — the
    /// transport, the toggle state, the status and the server's message.
    /// Never the user's text.
    private func recordFailedSend(_ error: Error) {
        let apiError = error as? APIError
        var properties: [String: String] = [
            "transport": transport.rawValue,
            "multi_model": multiModelEnabled ? "true" : "false",
            "error_kind": apiError?.telemetryKind ?? String(describing: type(of: error)),
        ]
        if let status = apiError?.httpStatusCode {
            properties["status"] = String(status)
        }
        if let message = apiError?.structuredError?.message {
            properties["server_message"] = String(message.prefix(APIRequestFailure.detailLimit))
        }
        log.error(
            "send failed transport=\(self.transport.rawValue, privacy: .public) kind=\(properties["error_kind"] ?? "", privacy: .public) status=\(properties["status"] ?? "-", privacy: .public)"
        )
        telemetry.track("chat_send_failed", properties: properties)
    }

    func openIntelligenceSettings() {
        onOpenIntelligenceSettings?()
    }

    func switchToManagedBrain() {
        recoveryActions = []
        recoveryRetryAfterSeconds = nil
        Task {
            do {
                if let llmPreferencesClient {
                    _ = try await llmPreferencesClient.put(LLMPreferencesPutRequest(
                        mode: .managed,
                        primaryProvider: .openRouter,
                        primaryModel: "",
                        fallbackChain: []
                    ))
                }
                await MainActor.run { self.phase = .idle }
            } catch {
                await MainActor.run { self.failSend(with: error) }
            }
        }
    }

    /// Programmatic seed — used by empty-state suggestion chips.
    func sendSuggestion(_ text: String) {
        composer = text
        send()
    }

    /// HER-153 — entry point from `VoiceModeController.onFinalTranscript`.
    /// Seeds the composer with the recognized text, flags the next
    /// reply as voice-originated, and triggers a normal send. Marker
    /// is consumed in `finalizeAssistantTurn` to decide whether to
    /// auto-speak.
    func sendVoiceTranscript(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        composer = trimmed
        lastInputWasVoice = true
        send()
    }

    private func applySavedHybridSettings() {
        guard let saved = savedHybridSettings?() else { return }
        hybridProfile = saved.profile
        hybridLocalFallbackEnabled = saved.localFallbackEnabled
        hybridCloudFallbackEnabled = saved.cloudFallbackEnabled
        syncLocalConversations = saved.syncLocalConversations
    }

    private func runSend(content: String) async {
        log.info(
            "send transport=\(self.transport.rawValue, privacy: .public) multiModel=\(self.multiModelEnabled) conversation=\(self.conversationID?.uuidString ?? "new", privacy: .public)"
        )
        // Private outranks the transport: the other two always use the server.
        switch isPrivate ? .hybrid : transport {
        case .memoryGrounded: await runMemoryGroundedSend(content: content)
        case .fresh: await runFreshSend(content: content)
        case .hybrid: await runHybridSend(content: content)
        }
    }

    private func runHybridSend(content: String) async {
        let localAvailable = await localExecutor?.isAvailable() == true
        let decision = HybridExecutionCoordinator().decide(
            profile: hybridProfile,
            capabilities: HybridExecutionCapabilities(
                localAvailable: localAvailable,
                cloudAvailable: cloudAvailable(),
                requiresCloudTool: multiModelEnabled,
                contextFitsLocally: messages.reduce(content.count) { $0 + $1.content.count } < 32000,
                localFallbackEnabled: hybridLocalFallbackEnabled,
                cloudFallbackEnabled: hybridCloudFallbackEnabled
            )
        )
        switch decision {
        case .cloud:
            executionLabel = "Cloud"
            await runMemoryGroundedSend(content: content)
        case let .unavailable(message):
            phase = .failed(message: message)
            cancelCelebration()
        case .local:
            guard let localExecutor else {
                phase = .failed(message: "No local model is configured.")
                return
            }
            var prepared: ConversationPrepareResponse?
            var degradedContext = false
            do {
                await localMemorySync?.synchronize()
                phase = .streaming
                clearPendingAssistant()
                pendingSources = []
                var prompt: [ChatMessage]
                if hybridProfile == .private || !syncLocalConversations {
                    prompt = messages.map { ChatMessage(role: $0.role.rawValue, content: $0.content) }
                    if hybridProfile != .private,
                       let cached = await localMemorySync?.context(for: content), !cached.isEmpty
                    {
                        let context = cached.map(\.content).joined(separator: "\n\n")
                        prompt.insert(ChatMessage(role: "system", content: "Relevant local memories:\n\(context)"), at: 0)
                    }
                } else {
                    do {
                        let id = try await ensureConversation()
                        let response = try await conversationsClient.prepare(
                            conversationID: id,
                            request: ConversationPrepareRequest(content: content)
                        )
                        prepared = response
                        prompt = response.messages
                        pendingSources = response.sources
                    } catch {
                        degradedContext = true
                        prompt = messages.map { ChatMessage(role: $0.role.rawValue, content: $0.content) }
                        if let cached = await localMemorySync?.context(for: content), !cached.isEmpty {
                            let context = cached.map(\.content).joined(separator: "\n\n")
                            prompt.insert(ChatMessage(role: "system", content: "Relevant local memories:\n\(context)"), at: 0)
                        }
                    }
                }
                executionLabel = degradedContext
                    ? "Offline local · \(localExecutor.modelID)"
                    : !syncLocalConversations
                    ? "Device-only · \(localExecutor.displayName) · \(localExecutor.modelID)"
                    : hybridProfile == .private
                    ? "Private · \(localExecutor.displayName) · \(localExecutor.modelID)"
                    : "Local · \(localExecutor.displayName) · \(localExecutor.modelID)"
                for try await delta in localExecutor.stream(messages: prompt) {
                    appendPendingAssistant(delta)
                    startTypewriter()
                }
                await drainTypewriter()
                if let prepared, let id = conversationID {
                    _ = try await conversationsClient.commit(
                        conversationID: id,
                        request: ConversationCommitRequest(
                            executionID: prepared.executionID,
                            content: pendingAssistant,
                            location: .localEndpoint,
                            provider: localExecutor.displayName,
                            model: localExecutor.modelID
                        )
                    )
                }
                finalizeAssistantTurn()
                phase = .idle
                celebrate()
            } catch is CancellationError {
                await cancelPreparedExecutionIfNeeded(prepared)
                drainTypewriterNow()
                phase = .idle
                cancelCelebration()
            } catch {
                await cancelPreparedExecutionIfNeeded(prepared)
                drainTypewriterNow()
                failSend(with: error)
                cancelCelebration()
            }
        }
    }

    private func cancelPreparedExecutionIfNeeded(_ prepared: ConversationPrepareResponse?) async {
        guard let prepared, let conversationID else { return }
        try? await conversationsClient.cancelPreparedExecution(
            conversationID: conversationID,
            executionID: prepared.executionID
        )
    }

    private func runMemoryGroundedSend(content: String) async {
        assistantActions.isStreaming = true
        defer {
            // Whatever the turn's actions were, they now sit under its last
            // message. A failed turn keeps the chips of changes that already
            // happened, but opens no screen.
            if case .failed = phase {
                assistantActions.abandonTurn(anchoredTo: messages.last?.id)
            } else {
                assistantActions.finishTurn(anchoredTo: messages.last?.id)
            }
        }
        do {
            let id = try await ensureConversation()
            phase = .streaming
            clearPendingAssistant()
            pendingSources = []
            // Drop any previous turn's run before this one can escalate, so a
            // stale follower cannot make this turn look delegated.
            dropFollower()

            let stream = conversationsClient.streamReply(
                conversationID: id,
                request: MessageStreamRequest(
                    content: content,
                    multiModel: multiModelEnabled
                        ? ChatMultiModelOptionsDTO(enabled: true, strategy: multiModelStrategy)
                        : nil
                )
            )
            for try await event in stream {
                if Task.isCancelled {
                    break
                }
                switch event {
                case let .source(hit):
                    pendingSources.append(hit)
                case let .token(delta):
                    appendPendingAssistant(delta)
                    startTypewriter()
                case let .summary(final):
                    // Server-provided final summary overrides the
                    // concatenated tokens. Some backends only emit a
                    // summary (no per-token deltas) — the typewriter reveals
                    // it progressively instead of popping it in at once.
                    if !final.isEmpty {
                        replacePendingAssistant(with: final)
                        startTypewriter()
                    }
                case let .fallback(notice):
                    fallbackNotice = notice
                case let .routing(event):
                    routingEvent = event
                case let .usage(usage):
                    routeUsage = usage
                case let .parallel(event):
                    reduceParallelEvent(event)
                case .followUps:
                    // HER-37b will surface these as tappable chips.
                    // For now they're observable but not stored.
                    continue
                case .linkSaved:
                    // HER-274 — server auto-captured a URL to the vault.
                    // Not surfaced in chat UI yet; the link will show up
                    // in the vault on next refresh.
                    continue
                case let .unrecognized(rawType):
                    // An event type the server ships ahead of this build.
                    // Skipping the frame is the whole point of the case —
                    // treating it as an error would kill the turn over one
                    // line the client happens not to know yet. The tag is
                    // logged rather than dropped, so "the server started
                    // sending something we ignore" leaves a trace instead of
                    // being invisible until someone reads this switch.
                    log.debug("ignoring unrecognized stream event: \(rawType, privacy: .public)")
                    continue
                case let .assistantAction(action):
                    // The assistant changed something in the app, or asks to
                    // (a space, a note's place, a memory). Sent only because
                    // this build declares `chat.app_actions`.
                    assistantActions.receive(action)
                case let .hermesRun(ref):
                    // The turn escalated to an agent run. The chat stream is
                    // about to close; the answer and the tool trail arrive on
                    // the run's own feed.
                    startFollowingRun(ref)
                case .done:
                    // NOT the end of a delegated turn. Finalizing here would
                    // commit an empty bubble and leave the run's answer with
                    // nowhere to land.
                    if runFollower != nil { return }
                    // Let the reveal finish typing the tail, then freeze the
                    // fully-revealed text into a finalized bubble.
                    await drainTypewriter()
                    finalizeAssistantTurn()
                    phase = .idle
                    celebrate()
                    return
                case let .error(message):
                    drainTypewriterNow()
                    phase = .failed(message: message)
                    cancelCelebration()
                    return
                case let .errorDetail(detail):
                    // A refusal the user can act on (LuminaVaultShared 5.20.0):
                    // the same buttons the HTTP path offers from its envelope.
                    drainTypewriterNow()
                    recoveryActions = detail.cta.compactMap(ChatRecoveryAction.init(ctaToken:))
                    phase = .failed(message: detail.message)
                    cancelCelebration()
                    return
                }
            }
            // Stream ended without `.done` (e.g. server hung up). Treat
            // any buffered text as a complete turn — unless the turn was
            // delegated, in which case the run feed is still working and the
            // composer must stay closed until it finishes.
            if runFollower != nil { return }
            await drainTypewriter()
            if !pendingAssistant.isEmpty {
                finalizeAssistantTurn()
            }
            phase = .idle
            celebrate()
        } catch is CancellationError {
            // User-initiated cancel via `cancel()` — reveal-all, preserve
            // partials (no point animating after teardown).
            drainTypewriterNow()
            if !pendingAssistant.isEmpty {
                finalizeAssistantTurn(playsCompletionHaptic: false)
            }
            phase = .idle
            cancelCelebration()
        } catch {
            drainTypewriterNow()
            failSend(with: error)
            cancelCelebration()
        }
    }

    /// `.fresh` transport — single POST to /v1/chat/completions. No
    /// streaming UI: the assistant turn lands fully formed when the
    /// server replies. Routes through BYO Hermes when configured.
    private func runFreshSend(content _: String) async {
        // Fresh mode doesn't allocate a server-side conversation row.
        // Mint a client-side UUID so the local cache still has a key
        // to snapshot under (one snapshot per "fresh session").
        if conversationID == nil {
            conversationID = UUID()
        }
        phase = .streaming
        clearPendingAssistant()
        pendingSources = []
        let history = messages.map { msg in
            ChatMessage(role: msg.role.rawValue, content: msg.content)
        }
        let request = ChatRequest(
            messages: history,
            model: nil,
            temperature: nil,
            stream: false
        )
        do {
            let response = try await chatClient.complete(request)
            // Reveal the one-shot reply through the same typewriter so ☁️ mode
            // feels consistent with the SSE path, then finalize.
            replacePendingAssistant(with: response.message.content)
            startTypewriter()
            await drainTypewriter()
            finalizeAssistantTurn()
            phase = .idle
            celebrate()
        } catch is CancellationError {
            drainTypewriterNow()
            phase = .idle
            cancelCelebration()
        } catch {
            drainTypewriterNow()
            let message = friendlyError(error)
            phase = .failed(message: message)
            cancelCelebration()
        }
    }

    /// Cycle the transport. Used by the toolbar toggle.
    func toggleTransport() {
        switch transport {
        case .memoryGrounded: transport = .fresh
        case .fresh: transport = .hybrid
        case .hybrid: transport = .memoryGrounded
        }
        schedulePersist()
    }

    /// Adopt a locally cached conversation snapshot.
    ///
    /// Pass an `id` to restore that specific thread, or `nil` for the
    /// most-recently-updated one. Returns whether a snapshot was adopted, so
    /// callers can fall through to their own empty state.
    ///
    /// Never clobbers a live conversation — if the VM already holds turns, the
    /// call is a no-op. That makes it safe from any lifecycle hook.
    @discardableResult
    func restore(conversationID id: UUID? = nil) async -> Bool {
        guard let store = historyStore else { return false }
        guard messages.isEmpty, conversationID == nil else { return false }
        let snapshot: ChatHistoryStore.Snapshot?
        do {
            if let id {
                snapshot = try await store.load(conversationID: id)
            } else {
                snapshot = try await store.loadMostRecent()
            }
        } catch {
            // Non-fatal — the caller falls back to a fresh chat.
            return false
        }
        guard let snapshot else { return false }
        conversationID = snapshot.id
        messages = snapshot.messages
        lastReadMessageID = snapshot.lastReadMessageID
        return true
    }

    /// Loads a persisted server conversation selected from the Chats inbox.
    /// The server is the source of truth; the local snapshot is consulted only
    /// to recover fields the wire DTO cannot carry, and as an offline fallback
    /// when the fetch fails outright.
    func loadConversation(id: UUID) async {
        guard !isStreaming, phase != .starting else { return }
        assistantActions.reset()
        phase = .starting
        fallbackNotice = nil
        routingEvent = nil
        routeUsage = nil
        clearPendingAssistant()
        pendingSources = []
        jobProposal = nil
        jobProposalAnchorID = nil
        reminderProposal = nil
        reminderProposalAnchorID = nil

        do {
            let detail = try await conversationsClient.get(id)
            conversationID = detail.conversation.id

            // The wire DTO carries neither the retrieval hits nor the model
            // that produced each turn (`ConversationMessageDTO` has only
            // `sourceMemoryIDs` + `parallelExecutionID`). This used to drop
            // every one of those fields on the floor, so a thread reopened
            // from the inbox lost its citation chips, its model badge, and the
            // link into its multi-model comparison. Two recoveries:
            //   1. `parallelExecutionID` comes straight off the DTO.
            //   2. The model and tool count now come off the wire
            //      (`ConversationMessageDTO.model` / `.toolCallCount`), so a
            //      thread first seen on another device keeps its badge. The
            //      local snapshot is still merged for retrieval hits, which
            //      the wire does not carry, and as the model fallback for
            //      turns recorded before the server persisted one.
            let cached = try? await historyStore?.load(conversationID: id)
            let cachedByID = Dictionary(
                (cached?.messages ?? []).map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            messages = detail.messages.map { message in
                let local = cachedByID[message.id]
                return Message(
                    id: message.id,
                    role: message.role,
                    content: message.content,
                    sources: local?.sources ?? [],
                    parallelExecutionID: message.parallelExecutionID,
                    // The wire now carries the model, so a thread first seen
                    // on another device keeps its badge. The local snapshot
                    // stays as the fallback for turns recorded before the
                    // server persisted this.
                    modelLabel: message.model ?? local?.modelLabel,
                    toolCallCount: message.toolCallCount,
                    origin: message.origin,
                    sourceLabel: message.sourceLabel,
                    createdAt: message.createdAt
                )
            }
            lastReadMessageID = cached?.lastReadMessageID
            phase = .idle
            schedulePersist()
            // Chips the local cache could not supply are hydrated from the
            // memory store after the transcript is on screen, so first paint
            // is never blocked on N memory reads.
            await hydrateSources(from: detail.messages)
        } catch is CancellationError {
            phase = .idle
        } catch {
            // Offline / server error: the thread may still be in the local
            // snapshot, which is the whole reason it is written. Showing the
            // cached turns beats showing an error over an empty transcript.
            if await restore(conversationID: id) {
                phase = .idle
            } else {
                failSend(with: error)
            }
        }
    }

    /// Fills in citation chips for turns the local snapshot could not cover,
    /// by reading each cited memory once. Ids are de-duplicated across the
    /// whole thread and fetched concurrently, so a 50-turn conversation costs
    /// one round of requests bounded by the number of *distinct* memories, not
    /// by the number of turns. Failures are silent — a missing chip is a
    /// cosmetic loss, not a reason to fail opening the thread.
    private func hydrateSources(from wire: [ConversationMessageDTO]) async {
        let alreadyHydrated = Set(messages.filter { !$0.sources.isEmpty }.map(\.id))
        let needed = wire.filter { !$0.sourceMemoryIDs.isEmpty && !alreadyHydrated.contains($0.id) }
        guard !needed.isEmpty else { return }

        let ids = Set(needed.flatMap(\.sourceMemoryIDs))
        let client = memoryClient
        let fetched: [UUID: MemoryDTO] = await withTaskGroup(of: (UUID, MemoryDTO?).self) { group in
            for id in ids {
                group.addTask { (id, try? await client.get(id: id)) }
            }
            var result: [UUID: MemoryDTO] = [:]
            for await(id, memory) in group {
                if let memory {
                    result[id] = memory
                }
            }
            return result
        }
        guard !fetched.isEmpty else { return }

        let hitsByMessage: [UUID: [QueryHitDTO]] = needed.reduce(into: [:]) { acc, message in
            let hits = message.sourceMemoryIDs.compactMap { memoryID -> QueryHitDTO? in
                guard let memory = fetched[memoryID] else { return nil }
                // `distance` is a retrieval-time score the transcript endpoint
                // does not persist; the chips only render `content`.
                return QueryHitDTO(
                    id: memory.id,
                    content: memory.content,
                    distance: 0,
                    createdAt: memory.createdAt
                )
            }
            if !hits.isEmpty {
                acc[message.id] = hits
            }
        }
        guard !hitsByMessage.isEmpty else { return }

        for index in messages.indices {
            if let hits = hitsByMessage[messages[index].id] {
                messages[index].sources = hits
            }
        }
        schedulePersist()
    }

    /// Debounce-persist current chat state. Called after every turn
    /// transition. 250ms window collapses bursts (multiple .token events
    /// finalizing into a single .done don't each trigger a write).
    private func schedulePersist() {
        guard let store = historyStore else { return }
        let snapshot = currentSnapshot()
        guard let snapshot else { return }
        persistTask?.cancel()
        persistTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !(Task.isCancelled) else { return }
            do { try await store.save(snapshot) } catch { _ = self /* swallow */ }
        }
    }

    private func currentSnapshot() -> ChatHistoryStore.Snapshot? {
        guard let id = conversationID else { return nil }
        return ChatHistoryStore.Snapshot(
            id: id,
            transport: transport,
            messages: messages,
            updatedAt: Date(),
            lastReadMessageID: lastReadMessageID
        )
    }

    /// Conversation rewind: trims this message and everything after it,
    /// returning the chat to its state just before this turn. The feasible
    /// form of "rollback" — Hermes-native checkpoints aren't exposed to the
    /// routed chat path, but LuminaVault owns the conversation history.
    func rewind(to message: Message) {
        guard canAcceptSend else { return }
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        trim(from: index)
    }

    /// Drop `messages[index...]` and clear any in-flight assistant state.
    ///
    /// Shared by `rewind(to:)`, `regenerate(_:)` and the edit-and-resend path
    /// so all three destructive routes behave identically — including the
    /// `schedulePersist()` that stops a trimmed turn reappearing on relaunch.
    ///
    /// Known accepted risk: a crash inside the 250ms persist debounce can
    /// resurrect the trimmed turns. That is pre-existing behaviour of the
    /// debounce, not new to these actions.
    private func trim(from index: Int) {
        guard messages.indices.contains(index) else { return }
        messages.removeSubrange(index...)
        clearPendingAssistant()
        pendingSources = []
        // The proposals and routing readout describe turns that no longer
        // exist. Leaving them up would attribute them to the wrong message.
        jobProposal = nil
        jobProposalAnchorID = nil
        reminderProposal = nil
        reminderProposalAnchorID = nil
        routingEvent = nil
        routeUsage = nil
        parallelExecution = nil
        schedulePersist()
    }

    /// Re-ask the question that produced `message`.
    ///
    /// Trims from the assistant turn and re-sends the user content directly
    /// above it, so the model answers the same prompt with fresh sampling.
    /// Deliberately unavailable while streaming — the stop button already
    /// covers that intent, and offering both races `finalizeAssistantTurn`.
    func regenerate(_ message: Message) {
        guard canAcceptSend else { return }
        guard message.role == .assistant else { return }
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        // The prompt is the nearest user turn above this answer.
        guard let userIndex = messages[..<index].lastIndex(where: { $0.role == .user }) else { return }

        let prompt = messages[userIndex].content
        trim(from: userIndex)
        composerModel.text = prompt
        send()
    }

    /// Load a user turn back into the composer for editing.
    ///
    /// Nothing is destroyed here — the transcript is only trimmed when the
    /// edited turn is actually sent, so backing out of an edit leaves the
    /// conversation exactly as it was.
    func beginEdit(_ message: Message) {
        guard canAcceptSend else { return }
        guard message.role == .user else { return }
        guard messages.contains(where: { $0.id == message.id }) else { return }
        composerModel.text = message.content
        composerModel.editingMessageID = message.id
    }

    /// Abandon an in-progress edit, leaving the transcript untouched.
    func cancelEdit() {
        composerModel.editingMessageID = nil
        composerModel.text = ""
    }

    /// HER-107 — long-press save assistant turn as a Memory row.
    /// User turns are excluded (the chat itself is the persistence) —
    /// the UI should only surface this action on assistant bubbles.
    func saveAsMemory(_ message: Message) {
        guard !message.content.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.memoryClient.upsert(
                    MemoryUpsertRequest(content: message.content)
                )
                await MainActor.run { self.showToast(.success, "Saved to memory") }
            } catch {
                let msg = (error as? APIError)?.errorDescription ?? error.localizedDescription
                await MainActor.run { self.showToast(.warning, "Save failed: \(msg)") }
            }
        }
    }

    /// Post the chat surface's one transient notice, replacing whatever was
    /// there. A single decay task means notices can't leave a stale bar behind
    /// when they overlap.
    func showToast(_ kind: ChatToast.Kind, _ text: String) {
        toast = ChatToast(kind: kind, text: text)
        toastDecayTask?.cancel()
        toastDecayTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: - Mascot

    /// Ends any celebration still showing — a new turn, a failure or a
    /// cancel supersedes it.
    private func cancelCelebration() {
        mascotDecayTask?.cancel()
        mascotDecayTask = nil
        if isCelebrating { isCelebrating = false }
    }

    /// Celebrate the finished turn, then fall back to idle after
    /// `MuseChatState.celebrationDuration` (contract: 1.2s). Cancellable so
    /// rapid-fire turns don't accumulate timers.
    private func celebrate() {
        cancelCelebration()
        isCelebrating = true
        mascotDecayTask = Task { [weak self] in
            try? await Task.sleep(for: MuseChatState.celebrationDuration)
            guard !Task.isCancelled else { return }
            self?.isCelebrating = false
        }
    }

    // MARK: - Typewriter reveal

    /// Spawn the reveal driver if not already running. Cheap no-op while a
    /// task is live, so it can be called on every `.token`/`.summary`.
    private func startTypewriter() {
        guard typewriterTask == nil else { return }
        typewriterTask = Task { [weak self] in
            await self?.pumpTypewriter()
        }
    }

    /// Advance `displayedAssistant` toward `pendingAssistant` on a ~60fps
    /// timer. Bounded drain: each tick reveals a fraction of the remaining
    /// gap, so any answer (incl. a one-shot Gemini dump) finishes in ~1s
    /// while the tail still feels typed. Self-clears when caught up.
    ///
    /// Each tick costs O(revealed this tick), not O(text so far). The old
    /// version recomputed the reveal position with
    /// `index(startIndex, offsetBy: displayedAssistant.count)` — a walk from
    /// the beginning of the string, 62 times a second. On a 4,000-character
    /// answer that is roughly a quarter of a million grapheme steps per second
    /// at the tail, all of it on the main actor, and it got worse the longer
    /// the answer ran. `revealCursor` carries the position forward instead.
    private func pumpTypewriter() async {
        while !Task.isCancelled {
            let cursor = revealCursor ?? pendingAssistant.startIndex
            let gap = pendingAssistant.distance(from: cursor, to: pendingAssistant.endIndex)
            if gap <= 0 {
                break
            }
            let stride = max(1, gap / 8)
            // `displayedAssistant` is always a prefix of `pendingAssistant`,
            // and `revealCursor` marks where that prefix ends, so the next
            // slice is `stride` characters forward from the cursor. Appending
            // tokens to `pendingAssistant` never moves the prefix the cursor
            // points into, which is why it stays valid across `.token` events.
            let next = pendingAssistant.index(cursor, offsetBy: stride)
            let revealed = pendingAssistant[cursor ..< next]
            displayedAssistant.append(contentsOf: revealed)
            revealCursor = next
            appendToStreamingMarkdown(String(revealed))
            try? await Task.sleep(for: .milliseconds(16))
        }
        typewriterTask = nil
    }

    /// Await the live reveal so it finishes typing the tail before we freeze
    /// the turn. Returns immediately if nothing is animating.
    private func drainTypewriter() async {
        await typewriterTask?.value
        // Guard against an interleaved write landing after the loop exited.
        if displayedAssistant.count < pendingAssistant.count {
            revealAllNow()
        }
    }

    /// Instant catch-up — reveal everything and tear down the driver. Used on
    /// cancel/error where animating is pointless.
    private func drainTypewriterNow() {
        typewriterTask?.cancel()
        typewriterTask = nil
        revealAllNow()
    }

    private func revealAllNow() {
        let cursor = revealCursor ?? pendingAssistant.startIndex
        let remainder = pendingAssistant[cursor...]
        displayedAssistant = pendingAssistant
        revealCursor = pendingAssistant.endIndex
        if !remainder.isEmpty {
            appendToStreamingMarkdown(String(remainder))
        }
    }

    /// Extend the block-boundary buffer and re-render the wikilink pass only
    /// when a new boundary actually landed. Between boundaries this is a plain
    /// character append and nothing downstream re-parses.
    private func appendToStreamingMarkdown(_ delta: String) {
        let committedBefore = streamingMarkdown.committed.count
        streamingMarkdown.append(delta)
        guard streamingMarkdown.committed.count != committedBefore else { return }
        streamingCommittedMarkdown = WikilinkParser.markdownByRenderingLinks(
            in: streamingMarkdown.committed
        )
    }

    /// Extend the authoritative buffer. Goes through here rather than
    /// mutating `pendingAssistant` inline so `hasPendingTurn` cannot drift.
    private func appendPendingAssistant(_ delta: String) {
        pendingAssistant.append(delta)
        refreshPendingTurnFlag()
    }

    /// Recompute the derived flag, writing only on a real change so observers
    /// are not notified once per token.
    private func refreshPendingTurnFlag() {
        let next = isStreaming || !pendingAssistant.isEmpty
        if hasPendingTurn != next {
            hasPendingTurn = next
        }
        let tokens = !pendingAssistant.isEmpty
        if hasFirstToken != tokens {
            hasFirstToken = tokens
        }
    }

    /// Clear both buffers and the reveal cursor together. Every wholesale
    /// write to `pendingAssistant` goes through this or
    /// ``replacePendingAssistant(with:)`` so the cursor can never be left
    /// pointing into a string that no longer has that prefix.
    private func clearPendingAssistant() {
        pendingAssistant = ""
        displayedAssistant = ""
        revealCursor = nil
        streamingMarkdown.reset()
        streamingCommittedMarkdown = ""
        refreshPendingTurnFlag()
    }

    /// Replace the authoritative buffer and re-reveal it from the start. Used
    /// by the `.summary` event, where the server's final text supersedes the
    /// concatenated tokens.
    private func replacePendingAssistant(with text: String) {
        pendingAssistant = text
        displayedAssistant = ""
        revealCursor = nil
        streamingMarkdown.reset()
        streamingCommittedMarkdown = ""
        refreshPendingTurnFlag()
    }

    /// - Parameter toolCallCount: The tools this turn ran, when the caller
    ///   knows better than the usage event — an escalated turn counts its own
    ///   run's calls. Otherwise the server's figure from `RouterUsageDTO` is
    ///   used, and `nil` from an older server stays `nil` rather than `0`.
    private func finalizeAssistantTurn(playsCompletionHaptic: Bool = true, toolCallCount: Int? = nil) {
        let assistant = Message(
            role: .assistant,
            content: pendingAssistant,
            sources: pendingSources,
            parallelExecutionID: parallelExecution?.id,
            modelLabel: routeUsage?.model ?? routingEvent?.activeRoutes.first?.model,
            toolCallCount: toolCallCount ?? routeUsage?.toolCallCount
        )
        messages.append(assistant)
        let spokenBody = pendingAssistant
        clearPendingAssistant()
        pendingSources = []
        schedulePersist()
        // HER-153 — speak reply iff the user's prompt was voice. Typed
        // prompts stay silent regardless of voice availability.
        if lastInputWasVoice {
            voice.speak(spokenBody)
        }
        lastInputWasVoice = false
        if hapticsEnabled, playsCompletionHaptic {
            completionHapticTrigger += 1
        }
    }

    /// Cancel the in-flight stream. Partial text already streamed is
    /// preserved as a complete assistant turn so the user can read it.
    /// Also silences Lumina mid-utterance if she's currently speaking.
    func cancel() {
        streamTask?.cancel()
        streamTask = nil
        // The stream's CancellationError path reveals + preserves partials;
        // tear the reveal driver down here so it can't outlive the stream.
        typewriterTask?.cancel()
        typewriterTask = nil
        if voice.isSpeaking {
            voice.stopSpeaking()
        }
    }

    /// Wipe the conversation client-side and forget the server id. Also
    /// clears the cached snapshot so the next launch starts blank. The
    /// server-side conversation row stays (call `conversationsClient.delete`
    /// separately to wipe that too).
    func reset() {
        cancel()
        mascotDecayTask?.cancel()
        persistTask?.cancel()
        typewriterTask?.cancel()
        typewriterTask = nil
        let oldID = conversationID
        conversationID = nil
        assistantActions.reset()
        messages = []
        clearPendingAssistant()
        pendingSources = []
        fallbackNotice = nil
        routingEvent = nil
        routeUsage = nil
        parallelExecution = nil
        stagedReferences = []
        lastReadMessageID = nil
        phase = .idle
        isCelebrating = false
        if let store = historyStore, let oldID {
            Task { try? await store.clear(conversationID: oldID) }
        }
    }

    private func reduceParallelEvent(_ event: ParallelStreamEventDTO) {
        if event.kind == .executionStarted || parallelExecution?.id != event.executionID {
            parallelExecution = ParallelChatExecution(
                id: event.executionID,
                strategy: event.strategy ?? multiModelStrategy,
                status: event.status ?? .running
            )
        }
        guard var execution = parallelExecution else { return }
        execution.status = event.status ?? execution.status
        if let outputID = event.outputID {
            if let index = execution.outputs.firstIndex(where: { $0.id == outputID }) {
                if let delta = event.delta {
                    execution.outputs[index].content.append(delta)
                }
                execution.outputs[index].status = event.status ?? execution.outputs[index].status
            } else {
                execution.outputs.append(ParallelChatOutput(
                    id: outputID,
                    participantID: event.participantID,
                    role: event.role ?? "Model",
                    route: event.route,
                    stage: event.stage ?? .answer,
                    round: event.round ?? 1,
                    content: event.delta ?? "",
                    status: event.status ?? .running
                ))
            }
        } else if event.kind == .outputFailed, let participantID = event.participantID,
                  let index = execution.outputs.firstIndex(where: { $0.participantID == participantID })
        {
            execution.outputs[index].status = .failed
        }
        parallelExecution = execution
    }
}

/// Throwing stub returned by the back-compat init. Lets ChatViewModel
/// keep a non-optional `chatClient` so the runtime switch is total. Any
/// `.fresh` send through the convenience init throws — callers that
/// flip the toggle without supplying a real chat client will see a
/// clean error instead of a silent no-op.
private struct NoChatClient: ChatClientProtocol {
    func complete(_: ChatRequest) async throws -> ChatResponse {
        throw APIError.unauthorized
    }
}

private struct NoMemoryClient: MemoryClientProtocol {
    func upsert(_: MemoryUpsertRequest) async throws -> MemoryUpsertResponse {
        throw APIError.unauthorized
    }

    func get(id _: UUID) async throws -> MemoryDTO {
        throw APIError.unauthorized
    }

    func patch(id _: UUID, _: MemoryPatchRequest) async throws -> MemoryDTO {
        throw APIError.unauthorized
    }

    func list(limit _: Int, offset _: Int) async throws -> MemoryListResponse {
        throw APIError.unauthorized
    }

    func search(_: MemorySearchRequest) async throws -> MemorySearchResponse {
        throw APIError.unauthorized
    }

    func delete(id _: UUID) async throws {
        throw APIError.unauthorized
    }
}
