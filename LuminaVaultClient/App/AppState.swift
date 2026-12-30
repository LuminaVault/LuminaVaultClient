// LuminaVaultClient/LuminaVaultClient/App/AppState.swift
import Foundation
import HealthKit
import LuminaVaultShared
import PostHog
import SwiftData
import SwiftUI
import WidgetKit

@Observable
@MainActor
final class AppState {
    var isAuthenticated = false
    var currentUserId: UUID? = nil
    var currentEmail: String? = nil
    /// HER-35: gate flag. False after a fresh signup; flips true after the
    /// user completes the "Create My Vault" screen (or for any user whose
    /// `M37` backfill set them to true).
    var vaultInitialized = false
    /// BYOK v2: bumped whenever the user saves a new LLM provider/model/mode in
    /// Settings → Intelligence. ChatView watches this and starts a fresh
    /// conversation so a thread never mixes turns from two different models.
    var llmConfigVersion = 0
    /// Cross-surface handoff from a memory detail into a newly-created routed
    /// conversation on the Think tab.
    var pendingChatConversationID: UUID?
    /// Settings → Think handoff: seed the composer, do not auto-send.
    var pendingChatPrefill: String?
    /// Bumped when a sheet `MainTabView` presented from a deep link (the
    /// brief, "What I learned") closes. Those sheets run on their own view
    /// models, so Home re-reads the counts its rows show when this moves.
    var homeGlanceRefreshToken = 0
    /// Bumped when the assistant changes spaces, notes or memories from chat
    /// or the Quick Assistant card. The screens that list them reload when
    /// their token moves, so a change made by asking shows without a pull.
    var spacesRevision = 0
    var vaultFilesRevision = 0
    var memoriesRevision = 0
    /// A space the assistant was asked to open. The Spaces tab pushes it once
    /// its list has loaded, then clears this.
    var pendingSpaceID: UUID?
    /// Bumped just before a sheet opens that the shell cannot see and no touch
    /// asked for just now (web sign-in approval on the app root, a late result on
    /// the Brain tab), so the Quick Assistant card closes first.
    var sheetRequestToken = 0
    /// Records a change the assistant made, so the screens showing it reload.
    func assistantChanged(_ resource: AssistantResourceDTO) {
        switch resource.kind {
        case .space:
            // Deleting a space moves its notes; renaming one retitles them.
            spacesRevision += 1
            vaultFilesRevision += 1
        case .vaultFile:
            vaultFilesRevision += 1
            // A deleted note takes its memories with it.
            if resource.change == .deleted { memoriesRevision += 1 }
        case .memory:
            memoriesRevision += 1
        case .unknown:
            // A kind this build does not know: reload what is cheap.
            spacesRevision += 1
        }
    }

    /// HER-238: timestamp of the most recent successful `/v1/auth/me` fetch.
    /// `nil` means we've never refreshed since sign-in. Used by
    /// `refreshCurrentUserIfNeeded(authClient:now:)` to debounce.
    private(set) var lastMeFetchAt: Date?
    /// HER-238: minimum gap between background `/v1/auth/me` calls. Keeps
    /// rapid foreground transitions from hammering the auth server.
    static let meRefreshInterval: TimeInterval = 300
    let keychain: KeychainService
    /// Apple Health bridge.
    ///
    /// This used to be a plain `let` defaulting to `nil`, and **nothing ever
    /// passed a value** — `LuminaVaultClientApp` calls `AppState()` with no
    /// arguments, so `HealthKitCoordinator` was never constructed anywhere in
    /// the app. Every `healthKit?.start()` optional-chained into nothing:
    /// no consent prompt, no background delivery, no sync, ever. The server's
    /// `health_events` cache was permanently empty as a result, which in turn
    /// made the Hermes health tooling permanently useless.
    ///
    /// It is now built lazily so it can share the authenticated HTTP client,
    /// mirroring `syncManager` / `vaultRepository`. Tests still inject their own.
    @ObservationIgnored private let injectedHealthKit: HealthKitCoordinator?
    @ObservationIgnored private(set) lazy var healthKit: HealthKitCoordinator? =
        injectedHealthKit ?? makeHealthKitCoordinator()
    /// HER-39: process-wide SwiftData container backing the local vault
    /// inventory, sync queue, and sync log. Built lazily on first read so
    /// tests can override via the in-memory container.
    let modelContainer: ModelContainer
    /// HER-39: actor-isolated on-disk vault manager. Reads/writes go through
    /// here so the FS boundary stays single-owner.
    let localVault: LocalVaultManager
    /// HER-39: live reachability signal observed by the sync engine and
    /// status banner. Reads must happen on the main actor.
    let networkMonitor: NetworkMonitor
    /// HER-39: lazily-built offline sync engine. First touch wires HTTP
    /// clients, the SwiftData-backed queue, and the on-disk vault. Lives
    /// for the process lifetime once constructed.
    /// Publishes memories to the on-device Spotlight index. Owned here so the
    /// sign-out teardown can clear it.
    @ObservationIgnored let spotlightIndexer = SpotlightIndexer()
    @ObservationIgnored private(set) lazy var syncManager: SyncManager = makeSyncManager()
    /// HER-39: feature-facing façade. UI code talks to the repository, never
    /// directly to `SyncManager` or the HTTP clients, so swapping the sync
    /// strategy stays a single-file change.
    @ObservationIgnored private(set) lazy var vaultRepository: VaultRepository = makeVaultRepository()
    /// HER-39: observable bridge of `SyncManager.state`. Subscribed exactly
    /// once via `bootstrapSyncObservation()` so SwiftUI can render the
    /// status banner + Settings row without each view spinning up its own
    /// observer.
    private(set) var syncState: SyncManager.SyncStateSnapshot = .idle
    // HER-237: process-wide single-flight refresh coordinator. Every
    // BaseHTTPClient minted via `makeHTTPClient()` shares it so concurrent
    // 401s collapse to one /v1/auth/refresh call.
    private let refreshCoordinator = TokenRefreshCoordinator()
    /// HER-185 — observable billing surface. Constructed lazily inside
    /// `handleAuthSuccess(_:)` so the RC `logIn` call and the
    /// `GET /v1/auth/me/billing` fetch are bound to a concrete user.
    /// `nil` between sign-out and the next sign-in; UI components that
    /// read tier state must tolerate this case.
    private(set) var billingService: BillingService?
    /// HER-185 — test-injectable factory for the RevenueCat-side adapter.
    /// Production defaults to `PurchasesProxyFactory.makeDefault()`, which
    /// returns a `LiveRevenueCatProxy` when `Purchases.configure(…)` ran
    /// or a `NoOpPurchasesProxy` when the RC key was absent/empty. Tests
    /// pass a `MockPurchasesProxy` so `BillingService` can be exercised
    /// without the RC SDK actually running.
    @ObservationIgnored var purchasesProxyFactory: @MainActor () -> PurchasesProxy = { PurchasesProxyFactory.makeDefault() }
    /// HER-211 — universal 402 → paywall presentation. Every
    /// `BaseHTTPClient` minted via `makeHTTPClient()` fires the
    /// `onPaymentRequired` callback on a 402; that callback sets this
    /// property, and `LuminaVaultClientApp` binds a root-level
    /// `.sheet(item:)` to it so the paywall presents regardless of
    /// which screen the failing call came from.
    var pendingPaywallID: PaywallPresentation?
    /// HER-214 — owns the POST/DELETE lifecycle for the APNS device
    /// token. Lazily built on first read so we don't spin up an HTTP
    /// client until a sign-in actually puts a token in flight.
    @ObservationIgnored private(set) lazy var deviceRegistration: DeviceRegistrationCoordinator = {
        DeviceRegistrationCoordinator(
            client: DeviceHTTPClient(client: makeHTTPClient())
        )
    }()
    /// HER-93 / HER-100 — server-tracked onboarding ladder. `nil` until
    /// `loadOnboardingState()` resolves on first authenticated launch.
    /// `LuminaVaultClientApp` reads `soulConfiguredCompleted` to decide
    /// whether to gate the main shell behind the SOUL.md quiz.
    var onboardingState: OnboardingStateDTO?
    private let sharedSessionKeychain = SharedSessionKeychain(accessGroup: Config.keychainAccessGroup)
    let activeVaultStore = ActiveVaultStore()
    /// Chats kept on this device for the signed-in account. One store per
    /// session: `signOut()` closes it and puts a new one in its place.
    @ObservationIgnored private(set) var chatHistory: ChatHistoryStore
    @ObservationIgnored private let makeChatHistory: () -> ChatHistoryStore
    /// Whose captures this device sends.
    @ObservationIgnored let captureAccount: CaptureAccount

    init(
        keychain: KeychainService = .shared,
        healthKit: HealthKitCoordinator? = nil,
        modelContainer: ModelContainer? = nil,
        localVault: LocalVaultManager = LocalVaultManager(),
        networkMonitor: NetworkMonitor? = nil,
        makeChatHistory: @escaping () -> ChatHistoryStore = { ChatHistoryStore() },
        captureAccount: CaptureAccount? = nil
    ) {
        self.keychain = keychain
        self.captureAccount = captureAccount ?? .live(token: { keychain.accessToken })
        self.makeChatHistory = makeChatHistory
        self.chatHistory = makeChatHistory()
        self.injectedHealthKit = healthKit
        self.modelContainer = modelContainer ?? SwiftDataStack.makePersistent()
        self.localVault = localVault
        self.networkMonitor = networkMonitor ?? NetworkMonitor()
        let hasStoredSession = keychain.accessToken != nil
        self.isAuthenticated = hasStoredSession && !keychain.biometricsEnabled
        // Persisted users that re-launched the app have already cleared the
        // vault gate; assume `true` so legacy installs don't get bounced to
        // CreateVaultView. Fresh signups overwrite this in handleAuthSuccess.
        self.vaultInitialized = hasStoredSession
        if isAuthenticated {
            sharedSessionKeychain.accessToken = keychain.accessToken
            // `self.` is load-bearing: inside init, a bare `healthKit` binds to
            // the (nil-defaulted) parameter rather than the lazy property —
            // which is exactly how this call silently did nothing for months.
            Task { await self.healthKit?.resumeIfAuthorized() }
            startRemindersSync()
            startPhotoIndex()
            startCalendarSync()
        }
    }

    var needsBiometricUnlock: Bool {
        keychain.accessToken != nil && keychain.biometricsEnabled && !isAuthenticated
    }

    /// Apple Integration P0b — always-on device-RPC executor (lazily built,
    /// started on auth, listens for server→device commands over /v1/ws).
    private var deviceCommandExecutor: DeviceCommandExecutor?

    /// Apple Reminders selective-sync — lazily built, started on auth.
    /// Consent-gated on the `reminders` domain; pushes EventKit reminder
    /// deltas to the server cache the Hermes `reminders_list` tool reads.
    private var remindersSync: RemindersSyncCoordinator?

    /// Apple Photos derived-text index coordinator. Lazily built, started on
    /// auth alongside HealthKit; consent-gated on `.photos` before any scan.
    @ObservationIgnored private lazy var photoIndexCoordinator: PhotoIndexCoordinator = {
        let httpClient = makeHTTPClient()
        return PhotoIndexCoordinator(
            service: PhotoIndexService(client: httpClient),
            consentClient: AppleConsentHTTPClient(client: httpClient),
        )
    }()

    /// Fires a consent-gated Photos index scan. No-op (and no system prompt)
    /// unless the user has allowed the `.photos` domain.
    private func startPhotoIndex() {
        let coordinator = photoIndexCoordinator
        Task { await coordinator.start() }
    }

    /// Apple Calendar (EventKit) selective-sync — lazily built, started on
    /// auth, consent-gated on `.calendar`. Pushes derived event metadata to
    /// the server cache so Hermes can read the schedule in the background.
    private var calendarSyncCoordinator: CalendarSyncCoordinator?

    private func startCalendarSync() {
        if calendarSyncCoordinator == nil {
            let http = makeHTTPClient()
            calendarSyncCoordinator = CalendarSyncCoordinator(
                service: CalendarSyncService(httpClient: http),
                consentClient: AppleConsentHTTPClient(client: http),
            )
        }
        let coordinator = calendarSyncCoordinator
        Task { await coordinator?.start() }
    }

    /// Foreground trigger — re-pushes the EventKit window so the server cache
    /// stays fresh between background change notifications.
    func syncCalendarOnForeground() {
        let coordinator = calendarSyncCoordinator
        Task { await coordinator?.sync() }
    }

    func unlockStoredSession() {
        guard keychain.accessToken != nil else { return }
        isAuthenticated = true
        vaultInitialized = true
        Task { await healthKit?.resumeIfAuthorized() }
        startDeviceCommandExecutor()
        startRemindersSync()
        startPhotoIndex()
        startCalendarSync()
    }

    private func startDeviceCommandExecutor() {
        if deviceCommandExecutor == nil {
            let keychain = self.keychain
            deviceCommandExecutor = DeviceCommandExecutor(
                baseURL: Config.apiBaseURL,
                tokenProvider: { @Sendable in keychain.accessToken },
                httpClient: makeHTTPClient(),
            )
        }
        let executor = deviceCommandExecutor
        Task { await executor?.start() }
    }

    /// Apple Reminders selective-sync — start on auth. Built lazily over a
    /// fresh HTTP client + AppleConsentHTTPClient; the coordinator self-gates
    /// on the `reminders` consent domain before touching EventKit.
    func startRemindersSync() {
        if remindersSync == nil {
            let httpClient = makeHTTPClient()
            remindersSync = RemindersSyncCoordinator(
                service: RemindersSyncService(httpClient: httpClient),
                consentClient: AppleConsentHTTPClient(client: httpClient),
            )
        }
        let coordinator = remindersSync
        Task { await coordinator?.start() }
    }

    /// App-foreground hook — re-pull reminders so edits made in the Reminders
    /// app while LuminaVault was backgrounded reach the cache.
    func syncRemindersOnForeground() {
        let coordinator = remindersSync
        Task { await coordinator?.sync() }
    }

    /// HER-39 — subscribes to `SyncManager` state changes and mirrors them
    /// into the main-actor `syncState` so SwiftUI observation flows. Safe
    /// to call repeatedly; subsequent calls re-replay the current snapshot.
    func bootstrapSyncObservation() {
        let manager = syncManager
        Task { [weak self] in
            await manager.addStateObserver { snapshot in
                Task { @MainActor in
                    self?.syncState = snapshot
                }
            }
        }
    }

    /// Builds the Health bridge against the shared authenticated HTTP client.
    /// Returns nil where HealthKit doesn't exist (Mac Catalyst, some iPads,
    /// simulators without a Health store) so callers keep their optional guard.
    private func makeHealthKitCoordinator() -> HealthKitCoordinator? {
        guard HKHealthStore.isHealthDataAvailable() else { return nil }
        return HealthKitCoordinator(service: HealthKitService(httpClient: makeHTTPClient()))
    }

    /// HER-39 — wires up the sync engine on first touch.
    private func makeSyncManager() -> SyncManager {
        let httpClient = makeHTTPClient()
        let queueStore = SyncQueueStore(modelContainer: modelContainer)
        return SyncManager(
            queue: queueStore,
            vaultClient: VaultHTTPClient(client: httpClient),
            kbCompileClient: KBCompileHTTPClient(client: httpClient),
            localVault: localVault,
            networkMonitor: networkMonitor
        )
    }

    private func makeVaultRepository() -> VaultRepository {
        let httpClient = makeHTTPClient()
        return VaultRepository(
            syncManager: syncManager,
            kbCompileClient: KBCompileHTTPClient(client: httpClient),
            vaultClient: VaultHTTPClient(client: httpClient),
            networkMonitor: networkMonitor,
            modelContainer: modelContainer,
            localVault: localVault,
            tenantIDProvider: { [weak self] in self?.currentUserId }
        )
    }

    /// HER-237 — produces a `BaseHTTPClient` wired with token injection,
    /// 401 auto-refresh, and a sign-out trigger when refresh fails. All
    /// per-feature HTTP clients (Vault, Spaces, Memory, Settings, …) MUST
    /// be built through this factory so they share the refresh coordinator.
    func makeHTTPClient() -> BaseHTTPClient { sharedHTTPClient }

    /// HER perf audit (C1a): `BaseHTTPClient` is `final … Sendable` with only
    /// `let` stored state, so one instance is safe to share process-wide.
    /// Memoized so `makeHTTPClient()` stops allocating three objects (bootstrap
    /// + `AuthHTTPClient` + `BaseHTTPClient`) on every SwiftUI `body` eval —
    /// `MainTabView` rebuilds every per-feature client on each tab switch.
    @ObservationIgnored private lazy var sharedHTTPClient: BaseHTTPClient = buildHTTPClient()

    private func buildHTTPClient() -> BaseHTTPClient {
        let keychain = self.keychain
        let sharedSessionKeychain = self.sharedSessionKeychain
        let coordinator = self.refreshCoordinator
        // Bootstrap client used solely for `/v1/auth/refresh`. Has no
        // refresh handler of its own, so a 401 on the refresh call itself
        // propagates as `.unauthorized` and the outer client signs the
        // user out.
        let bootstrap = BaseHTTPClient(tokenProvider: { nil })
        let authClient = AuthHTTPClient(client: bootstrap)

        return BaseHTTPClient(
            tokenProvider: { keychain.accessToken },
            vaultProvider: { [activeVaultStore] in await activeVaultStore.selectedVaultID() },
            refreshHandler: { @MainActor in
                guard let token = keychain.refreshToken else {
                    throw APIError.unauthorized
                }
                let response = try await authClient.refreshToken(token)
                keychain.accessToken = response.accessToken
                keychain.refreshToken = response.refreshToken
                sharedSessionKeychain.accessToken = response.accessToken
                return response.accessToken
            },
            onAuthFailure: { [weak self] in
                await self?.signOut()
            },
            onPaymentRequired: { [weak self] paywallID, requiredTier in
                // HER-211 — root-level paywall presentation. The server's
                // hint (or "default") drives which RC offering renders;
                // `LuminaVaultClientApp` binds a `.sheet(item:)` to
                // `pendingPaywallID` so this hops onto the main actor
                // and surfaces the sheet wherever the user is.
                //
                // `requiredTier` used to be dropped here. The server only
                // started sending it alongside the free tier, and without it
                // the sheet cannot say which plan the user would be buying —
                // which is the whole reason the field was added.
                //
                // With nothing on sale there is no sheet to show; the caller
                // still gets the thrown error.
                await MainActor.run {
                    guard BillingService.sellsPlans(self?.billingService) else { return }
                    self?.pendingPaywallID = PaywallPresentation(
                        id: paywallID ?? "default",
                        requiredTier: requiredTier
                    )
                }
            },
            onRequestFailure: { failure in
                RequestFailureBreadcrumbs.record(failure)
            },
            refreshCoordinator: coordinator
        )
    }

    /// HER-107 — Conversations client factory. Mirrors `makeHTTPClient()`
    /// so the Conversations endpoints share the refresh coordinator and
    /// the bearer-token provider. Used by the chat surface in the Think
    /// tab.
    func makeConversationsClient() -> any ConversationsClientProtocol {
        ConversationsHTTPClient(client: makeHTTPClient())
    }

    func makeRouterClient() -> any RouterClientProtocol {
        RouterHTTPClient(client: makeHTTPClient())
    }

    func openChat(conversationID: UUID) {
        pendingChatConversationID = conversationID
    }

    func openChat(prefill: String) {
        pendingChatPrefill = prefill
    }

    /// HER-107 — non-streaming chat client (BYO-Hermes-aware
    /// `/v1/chat/completions`). Paired with the conversations client as
    /// the "fresh" transport in the chat surface's mode toggle.
    func makeChatClient() -> any ChatClientProtocol {
        ChatHTTPClient(client: makeHTTPClient())
    }

    /// GET /v1/me/resurface — the "to revisit" queue behind Home's card,
    /// its tile and the Daily review list.
    func makeResurfaceClient() -> any ResurfaceClientProtocol {
        ResurfaceHTTPClient(client: makeHTTPClient())
    }

    /// `/v1/community` — the global board, the AI Daily Post on Home and the
    /// palette's "Community" entry.
    func makeCommunityClient() -> any CommunityClientProtocol {
        CommunityHTTPClient(client: makeHTTPClient())
    }

    /// GET /v1/me/recap — Home's "Your week" strip and the recap sheet.
    func makeRecapClient() -> any RecapClientProtocol {
        RecapHTTPClient(client: makeHTTPClient())
    }

    func makePeriodRecapClient() -> any PeriodRecapClientProtocol {
        PeriodRecapHTTPClient(client: makeHTTPClient())
    }

    /// GET /v1/me/learned — Home's "Confirm what I learned" row and the
    /// "What I learned this week" sheet.
    func makeLearnedClient() -> any LearnedClientProtocol {
        LearnedHTTPClient(client: makeHTTPClient())
    }

    /// `/v1/me/brief` — the daily brief's cards and their 👍 / 👎 / dismiss.
    func makeBriefClient() -> any BriefClientProtocol {
        BriefHTTPClient(client: makeHTTPClient())
    }

    /// `/v1/calendar/events/{id}/brief` — the pre-meeting brief a
    /// `luminavault://meeting/<id>` push opens.
    func makeMeetingBriefClient() -> any MeetingBriefClientProtocol {
        MeetingBriefHTTPClient(client: makeHTTPClient())
    }

    /// `/v1/me/commitments` — the brief's Open loops and the full list.
    func makeCommitmentsClient() -> any CommitmentsClientProtocol {
        CommitmentsHTTPClient(client: makeHTTPClient())
    }

    /// `/v1/me/improvement` — the SOUL changes' Keep / Forget in "What I
    /// learned this week" (approve / reject a pending change).
    func makeSelfImprovementClient() -> any SelfImprovementClientProtocol {
        SelfImprovementHTTPClient(client: makeHTTPClient())
    }

    /// HER-293 / HER-108 — memory-compile HTTP client (POST
    /// `/v1/memory-compile` and `GET /v1/memory-compile/pending`; HER-240
    /// renamed both from `/v1/kb-compile`). Used by `SyncAndLearnViewModel`
    /// to drive the disable-on-zero state, and by the guided-start card to
    /// decide whether its Sync & Learn step can complete at all.
    func makeKBCompileClient() -> any KBCompileClientProtocol {
        KBCompileHTTPClient(client: makeHTTPClient())
    }

    /// HER-288 / HER-108 — WS subscription to `/v1/ws` decoded as
    /// `KBCompileProgressEvent` frames. Token provider is read fresh per
    /// connect attempt so token refreshes propagate without recreating
    /// the client.
    func makeKBCompileWebSocketClient() -> any KBCompileWebSocketClientProtocol {
        let keychain = self.keychain
        return KBCompileWebSocketClient(
            baseURL: Config.apiBaseURL,
            tokenProvider: { @Sendable in keychain.accessToken },
        )
    }

    /// HER-290 / HER-108 — memory HTTP client (PATCH approve/reject).
    func makeMemoryClient() -> any MemoryClientProtocol {
        MemoryHTTPClient(client: makeHTTPClient())
    }

    func makeBillingClient() -> any BillingClientProtocol {
        BillingHTTPClient(client: makeHTTPClient())
    }

    func handleAuthSuccess(_ response: AuthResponse) async {
        keychain.accessToken = response.accessToken
        keychain.refreshToken = response.refreshToken
        sharedSessionKeychain.accessToken = response.accessToken
        currentUserId = response.userId
        captureAccount.remember(response.userId)
        currentEmail = response.email
        await activeVaultStore.restore(for: response.userId)
        try? await chatHistory.claim(for: response.userId)
        vaultInitialized = response.vaultInitialized
        isAuthenticated = true
        Task { await healthKit?.resumeIfAuthorized() }
        startRemindersSync()
        startPhotoIndex()
        startCalendarSync()
        // PostHog: identify by the opaque user id, never the email. The web
        // client and the server key their events on the same id, so one
        // account is one person across all three surfaces.
        PostHogSDK.shared.identify(response.userId.uuidString)
        // HER-185 — bind RC identity to the server-side user and pull the
        // authoritative billing snapshot. Service stays nil until the
        // first sign-in so cold-launch + unauthenticated paths skip RC.
        let billing = BillingService(
            client: makeBillingClient(),
            purchases: purchasesProxyFactory()
        )
        billingService = billing
        Task { await billing.bootstrap(userID: response.userId) }
    }

    /// HER-214 — DELETE the registered APNS device-token row BEFORE the
    /// keychain is wiped so the call still has a valid bearer. Failures
    /// are logged and swallowed by the coordinator; the local sign-out
    /// proceeds either way.
    func signOut() async {
        await deviceRegistration.unregisterCurrentToken()
        // PostHog: capture sign-out then reset the anonymous distinct ID
        PostHogSDK.shared.capture("user_signed_out")
        PostHogSDK.shared.reset()
        Task { await healthKit?.stop() }
        remindersSync?.stop()
        remindersSync = nil
        calendarSyncCoordinator?.stop()
        calendarSyncCoordinator = nil
        // HER-185 — tear down RC identity + customer-info stream before we
        // drop the user from local state. Snapshot the service so the
        // detached task can run after `billingService` is nilled out.
        if let billing = billingService {
            Task { await billing.teardown() }
        }
        billingService = nil
        await activeVaultStore.clearCachedSelection()
        // The Spotlight index outlives the session and is device-wide. Leaving
        // this user's note titles searchable after sign-out would expose them
        // to whoever signs in next.
        Task { await spotlightIndexer.removeAll() }
        // Same reasoning for the chats kept on this device.
        let endedChatHistory = chatHistory
        chatHistory = makeChatHistory()
        try? await endedChatHistory.close()
        // Same reasoning for the widget: its snapshot lives in the shared App
        // Group container and renders on the home screen, so leaving it would
        // show one user's note titles to whoever signs in next.
        WidgetSnapshotStore.clear()
        WidgetCenter.shared.reloadTimelines(ofKind: "LuminaVaultWidgets")
        ResurfaceWidgetStore.shared.clear()
        WidgetCenter.shared.reloadTimelines(ofKind: ResurfaceWidgetStore.widgetKind)
        sharedSessionKeychain.clear()
        keychain.clearAll()
        currentUserId = nil
        currentEmail = nil
        vaultInitialized = false
        isAuthenticated = false
        lastMeFetchAt = nil
        onboardingState = nil
    }

    /// HER-100 — Onboarding state HTTP client factory. Used by the SOUL
    /// quiz gate to read the current ladder and by the confirm step to
    /// latch `soulConfiguredCompleted` on save.
    func makeOnboardingClient() -> any OnboardingClientProtocol {
        OnboardingHTTPClient(client: makeHTTPClient())
    }

    /// HER-300 — LLM preferences client factory (`GET`/`PUT
    /// /v1/me/preferences/llm`). The Choose-Your-Brain onboarding gate
    /// and the Settings → Intelligence pane both build off this; sharing
    /// the factory keeps the refresh-coordinator-aware HTTP client
    /// consistent.
    func makeLLMPreferencesClient() -> LLMPreferencesHTTPClient {
        LLMPreferencesHTTPClient(client: makeHTTPClient())
    }

    /// HER-300 — Providers client factory (per-user credential CRUD for
    /// the BYOK flow). Used by the Choose-Your-Brain gate to push the
    /// existing `ProvidersPaneView` when the user selects "Use my own
    /// API key", so onboarding can reuse the live Settings surface
    /// instead of duplicating credential UI.
    func makeProvidersClient() -> any ProvidersClientProtocol {
        ProvidersHTTPClient(client: makeHTTPClient())
    }

    /// HER-100 — SOUL.md client factory. Mirrors the existing
    /// `SoulHTTPClient` wiring used by Settings → Server Connection so
    /// the quiz confirm step can `PUT /v1/soul` against the same
    /// refresh-coordinator-aware HTTP client.
    func makeSoulClient() -> any SoulClientProtocol {
        SoulHTTPClient(client: makeHTTPClient())
    }

    /// HER-93 — pull the current onboarding ladder from the server.
    /// Debounce-free: callers (`LuminaVaultClientApp.task(id: isAuthenticated)`)
    /// invoke this once per sign-in, and the SOUL confirm step refreshes
    /// the snapshot on successful save by handing back the patched DTO.
    func loadOnboardingState() async {
        guard isAuthenticated else { return }
        do {
            onboardingState = try await makeOnboardingClient().get()
        } catch APIError.unauthorized {
            // HER-237 already drove sign-out; nothing left to do.
        } catch {
            // Network / 5xx — keep stale (or nil) state; the gate
            // tolerates `nil` by deferring the quiz until the next
            // fetch succeeds.
        }
    }

    /// HER-300 — optimistic in-memory latch after Choose-Your-Brain so the
    /// shell can advance even when the PATCH / subsequent GET is flaky.
    /// Pair with the AppStorage local flag in `LuminaVaultClientApp`.
    func markBrainConfiguredCompletedLocally() {
        guard let current = onboardingState else {
            onboardingState = OnboardingStateDTO(
                signupCompleted: true,
                signupCompletedAt: nil,
                emailVerifiedCompleted: true,
                emailVerifiedCompletedAt: nil,
                soulConfiguredCompleted: true,
                soulConfiguredCompletedAt: nil,
                firstCaptureCompleted: false,
                firstCaptureCompletedAt: nil,
                firstKBCompileCompleted: false,
                firstKBCompileCompletedAt: nil,
                firstQueryCompleted: false,
                firstQueryCompletedAt: nil,
                brainConfiguredCompleted: true,
                brainConfiguredCompletedAt: Date()
            )
            return
        }
        onboardingState = OnboardingStateDTO(
            signupCompleted: current.signupCompleted,
            signupCompletedAt: current.signupCompletedAt,
            emailVerifiedCompleted: current.emailVerifiedCompleted,
            emailVerifiedCompletedAt: current.emailVerifiedCompletedAt,
            soulConfiguredCompleted: current.soulConfiguredCompleted,
            soulConfiguredCompletedAt: current.soulConfiguredCompletedAt,
            firstCaptureCompleted: current.firstCaptureCompleted,
            firstCaptureCompletedAt: current.firstCaptureCompletedAt,
            firstKBCompileCompleted: current.firstKBCompileCompleted,
            firstKBCompileCompletedAt: current.firstKBCompileCompletedAt,
            firstQueryCompleted: current.firstQueryCompleted,
            firstQueryCompletedAt: current.firstQueryCompletedAt,
            brainConfiguredCompleted: true,
            brainConfiguredCompletedAt: current.brainConfiguredCompletedAt ?? Date(),
            // Carried, not defaulted. This rebuilds the row field by field,
            // so anything left out is silently cleared — and clearing the
            // dismissal un-hides the guided-start card until the next GET
            // puts it back.
            guidedStartDismissedAt: current.guidedStartDismissedAt
        )
    }

    /// HER-238 — fetch `/v1/auth/me` on app resume to keep `currentUserId`
    /// and `currentEmail` in sync with the server. Debounced via
    /// `meRefreshInterval` so rapid foreground transitions don't hammer
    /// the auth server.
    ///
    /// - 401: silently ignored. The HER-237 interceptor will already have
    ///   driven a sign-out by the time this returns, so there's nothing
    ///   more to do here.
    /// - Other failures (network, 5xx): logged via the caller (we don't
    ///   surface UI errors for a background refresh) and the stale state
    ///   is preserved.
    func refreshCurrentUserIfNeeded(
        authClient: AuthClientProtocol,
        now: Date = .now
    ) async {
        guard isAuthenticated else { return }
        if let last = lastMeFetchAt,
           now.timeIntervalSince(last) < Self.meRefreshInterval {
            return
        }
        do {
            let me = try await authClient.getMe()
            lastMeFetchAt = now
            if currentUserId != me.userId {
                currentUserId = me.userId
                await activeVaultStore.restore(for: me.userId)
                try? await chatHistory.claim(for: me.userId)
                // Re-identify only when the account moved; otherwise we'd
                // spam identify on every foreground.
                PostHogSDK.shared.identify(me.userId.uuidString)
            }
            if currentEmail != me.email { currentEmail = me.email }
        } catch APIError.unauthorized {
            // HER-237 interceptor already signed user out — nothing left to do.
        } catch {
            // Network / 5xx — keep stale state.
        }
    }
}
