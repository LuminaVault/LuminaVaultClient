// LuminaVaultClient/LuminaVaultClient/Features/MainTabView.swift
//
// The app shell: a native `TabView` with five tabs — Home, Spaces, AI, Brain,
// Insights — each owning its own `NavigationStack` and large title. The brand
// survives as the root tint and the app icon; the chrome is the system's.
//
// Settings is a sheet from Home rather than a tab, and capture is the Home
// composer rather than a floating button over the bar.
import SwiftUI

struct MainTabView: View {
    /// Tab identity. The raw values are load-bearing: `\.lvActiveTab`
    /// consumers (Rive mascots, particle fields, the Brain graph) compare
    /// them literally to decide whether to run their animation.
    enum AppTab: String, CaseIterable, Hashable {
        case home
        case workspaces
        case think
        case brain
        case reflect
    }

    @Environment(AppState.self) private var appState
    @Environment(NotificationRouter.self) private var notificationRouter
    @Environment(WorkspaceSelection.self) private var workspaceSelection
    @Environment(\.captureCoordinator) private var captureCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.lvPalette) private var palette

    @State private var selection: AppTab = .home
    /// The latest way into the Brain tab; the tab applies each once.
    @State private var brainEntry: BrainEntryRequest?
    /// Only grows: the token of the last request made, applied or not.
    @State private var brainEntryToken = 0
    /// Phase 1 — non-nil while an approval / run-completed push is being
    /// shown. `.sheet(item:)` needs an `Identifiable`, and a bare `UUID?`
    /// would re-present for the same run on every republished deep link.
    @State private var pendingHermesRunID: HermesRunPresentation?
    /// Non-nil while a workflow push is being shown. Studio is not a tab any
    /// more, and a run is a modal errand rather than a place.
    @State private var pendingWorkflow: WorkflowPresentation?
    /// A workflow push that arrived while the Settings sheet was up. Only one
    /// sheet can be presented from this view at a time, so the run waits here
    /// until Settings has finished dismissing and is presented from its
    /// `onDismiss`.
    @State private var workflowAfterSettings: WorkflowPresentation?
    /// Non-nil while a `luminavault://memory/<id>` link is being shown.
    @State private var pendingMemory: MemoryPresentation?
    /// A memory link that arrived while Settings was up; presented from
    /// Settings' `onDismiss`, the same hand-over the workflow push uses.
    @State private var memoryAfterSettings: MemoryPresentation?
    /// True while a `luminavault://learned` link is being shown.
    @State private var showingLearned = false
    /// A learned link that arrived while Settings was up; same hand-over.
    @State private var learnedAfterSettings = false
    /// True while a `luminavault://brief` link is being shown.
    @State private var showingBrief = false
    /// A brief link that arrived while Settings was up; same hand-over.
    @State private var briefAfterSettings = false
    /// Non-nil while a `luminavault://meeting/<id>` link is being shown.
    @State private var pendingMeeting: MeetingPresentation?
    /// A meeting link that arrived while Settings was up; same hand-over.
    @State private var meetingAfterSettings: MeetingPresentation?
    @State private var showSettings = false
    @AppStorage("lv.chat.hapticsEnabled") private var hapticsEnabled = true
    @State private var tabHapticTrigger = 0
    @State private var captureFailures: CaptureFailuresStore?
    /// An ingestion push names a batch that is waiting for its files. The
    /// capture sheet opens on Files with that batch preselected.
    @State private var ingestionBatchID: UUID?
    @State private var showingIngestionCapture = false
    /// "Get started with Hermie". Created here because the shell is the only
    /// place that owns all three of its needs: the card lives on Home, the
    /// spotlight overlay must sit on the `TabView` to see every tab's
    /// anchors, and step 3 is a tab switch. Everything below reads it out of
    /// the environment.
    @State private var guided: GuidedStartCoordinator?
    /// Agent runs still working, for the banner shown on the other tabs.
    @State private var shellActivity = ShellActivity()
    @State private var showCommandPalette = false
    /// Settings chosen from the palette. Only one sheet can be up at a time,
    /// so it opens from the palette's `onDismiss`, the same hand-over the
    /// workflow push uses with Settings.
    @State private var settingsAfterPalette = false
    /// Community chosen from the palette; opens on the palette's dismiss,
    /// the same hand-over Settings uses.
    @State private var communityAfterPalette = false
    @State private var showCommunity = false
    /// From `GET /v1/community/me`. The palette offers Community only when
    /// the board is on — there is no tab for it.
    @State private var communityEnabled = false
    /// Non-nil while the Quick Assistant card is up. One per opening.
    @State private var quickAssistant: QuickAssistantSession?
    @State private var quickAssistantHapticTrigger = 0
    /// Settings opened to Data Access, for a Quick Assistant permission card.
    @State private var settingsStartsAtDataAccess = false

    var body: some View {
        VStack(spacing: 0) {
            // HER-39 — pinned sync status. Hidden when idle.
            SyncStatusBanner()

            // An escalated turn keeps running after you leave the AI tab; this
            // is how you find your way back to it. Absent the rest of the time,
            // including on the AI tab, where the trail already says so.
            if shellActivity.busy, selection != .think {
                AgentWorkingBanner(count: shellActivity.runIDs.count) {
                    selection = .think
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            TabView(selection: $selection) {
                Tab("Home", systemImage: "house", value: AppTab.home) {
                    homeTab
                }

                // HER-249 — Workspaces wraps Spaces with workspace-aware
                // chrome. Underlying file/folder UI is unchanged for v1.
                Tab("Spaces", systemImage: "folder", value: AppTab.workspaces) {
                    spacesTab
                }

                // HER-107 — multi-turn chat. Memory-grounded mode streams over
                // SSE; fresh mode hits /v1/chat/completions.
                Tab("AI", systemImage: "sparkles", value: AppTab.think) {
                    aiTab
                }

                // HER-235 — the Obsidian-style knowledge graph.
                Tab("Brain", systemImage: "brain", value: AppTab.brain) {
                    brainTab
                }

                Tab("Insights", systemImage: "chart.line.uptrend.xyaxis", value: AppTab.reflect) {
                    insightsTab
                }
            }
            .environment(\.lvActiveTab, selection.rawValue)
            .modifier(TabBarMinimizeOnScrollDown())
            .aiTabLongPress(coveredByModal: quickAssistant != nil, perform: openQuickAssistant)
        }
        // With `coveredByModal`, this keeps VoiceOver on the card: this one
        // hides the banners above the tabs.
        .accessibilityHidden(quickAssistant != nil)
        .lvAnimation(LVMotion.standard, value: shellActivity.busy && selection != .think)
        .environment(shellActivity)
        .environment(\.lvShowInGraph, { id in showInGraph(id) })
        .background { keyboardShortcuts }
        .sheet(isPresented: $showCommandPalette, onDismiss: {
            if communityAfterPalette {
                communityAfterPalette = false
                showCommunity = true
                return
            }
            guard settingsAfterPalette else { return }
            settingsAfterPalette = false
            showSettings = true
        }, content: {
            CommandPaletteView(entries: Self.paletteEntries(communityEnabled: communityEnabled)) { entry in
                runPaletteEntry(entry)
            }
        })
        // Outside the `VStack`, not on the `TabView` inside it: anchors still
        // travel up from every tab, and the dim now also covers
        // `SyncStatusBanner()`, which otherwise sat undimmed and tappable
        // above a spotlight that was supposedly the only thing on screen.
        // Lower than this and the other tabs' anchors never arrive at all.
        // `activeTab` is passed so a background tab's lingering, stale
        // anchors are dropped instead of being spotlighted.
        .guidedSpotlight(
            step: guided?.activeStep,
            activeTab: guidedTab(for: selection),
            hermieState: guided?.hermieState ?? .thinking,
            onSkip: { guided?.skip() }
        )
        // The last latch flipping is the whole point of the wizard, so the
        // celebration is hosted where nothing can clip it.
        .overlay(ConfettiOverlay(trigger: guided?.confettiTrigger ?? 0))
        // Last of the overlays, so it covers the banners, the tab bar and a
        // spotlight. It is not a sheet, so the one-sheet rule does not apply,
        // but see `QuickAssistantCloseTriggers` for what closes it.
        .overlay { quickAssistantOverlay }
        .environment(guided)
        .environment(\.lvReopenGuidedStart, guided.map { coordinator in
            {
                // Back to Home: "Show me around" is meaningless on a tab
                // that does not host the card. Settings closes itself.
                selection = .home
                Task { await coordinator.showMeAround() }
            }
        })
        .task {
            guard guided == nil else { return }
            let coordinator = GuidedStartCoordinator.live(appState: appState)
            guided = coordinator
            // The visibility rule renders nothing until a snapshot is in
            // hand, so the card cannot flash in and out on a cold launch.
            await coordinator.refresh()
        }
        .onChange(of: guided?.requestedTab) { _, requested in
            // Step 3 lives on the AI tab. The coordinator asks in its own
            // two-case vocabulary; mapping it to `AppTab` is the shell's job.
            guard let requested else { return }
            selection = appTab(for: requested)
        }
        // Cyan is the interactive colour (selected tab, toggles, links, the
        // ~150 ProgressViews that inherit it); gold stays a brand accent.
        .tint(palette.primary)
        .onChange(of: selection) { oldValue, newValue in
            guard oldValue != newValue, hapticsEnabled else { return }
            tabHapticTrigger += 1
        }
        .onChange(of: appState.pendingChatConversationID) { _, conversationID in
            guard conversationID != nil else { return }
            // Opening a chat from inside Settings (a job's "Created from a
            // chat") would otherwise switch tabs underneath the sheet.
            showSettings = false
            selection = .think
        }
        .onChange(of: appState.pendingChatPrefill) { _, prefill in
            guard prefill != nil else { return }
            selection = .think
        }
        .onChange(of: notificationRouter.pendingDeepLink) { _, deepLink in
            // Phase 1 — an approval or run-completed push. Presented as a
            // sheet rather than a tab switch: the run is a modal errand, and
            // a blocked approval should land on top of whatever the user was
            // doing instead of rearranging their app.
            if case .hermesRun(let runID) = deepLink {
                pendingHermesRunID = HermesRunPresentation(id: runID)
                notificationRouter.pendingDeepLink = .none
            }
            // A workflow push. This view owns the link end to end: it is
            // consumed here and the run id is handed to `WorkflowListView`,
            // which is hosted both by the sheet below and by a Settings row
            // and so cannot consume the link for itself without racing.
            if case .workflow(let runID) = deepLink {
                _ = notificationRouter.consume()
                let presentation = WorkflowPresentation(id: runID)
                if showSettings {
                    // SwiftUI presents one sheet at a time: asking for the
                    // workflow sheet now would be dropped. Close Settings and
                    // let its `onDismiss` hand over.
                    workflowAfterSettings = presentation
                    showSettings = false
                } else {
                    pendingWorkflow = presentation
                }
            }
        }
        .sheet(item: $pendingHermesRunID) { presentation in
            let runsClient = HermesRunsHTTPClient(client: appState.makeHTTPClient())
            NavigationStack {
                HermesRunDetailView(
                    vm: HermesRunDetailViewModel(client: runsClient, runID: presentation.id)
                )
            }
        }
        .sheet(item: $pendingWorkflow) { presentation in
            // Studio no longer owns a stack — it is pushed from a Settings row
            // as well as presented here — so the presenter supplies one.
            //
            // The deep link was already consumed in `onChange` above; what
            // reaches Studio is a plain run id, which it pushes on appear.
            NavigationStack {
                WorkflowListView(
                    client: WorkflowsHTTPClient(client: appState.makeHTTPClient()),
                    memoryClient: memoryUpsertClient,
                    initialRunID: presentation.id
                )
            }
        }
        .sheet(item: $pendingMemory) { presentation in
            MemoryDetailSheet(
                memoryID: presentation.id,
                client: memoryUpsertClient,
                spacesClient: spacesClient
            )
        }
        // Both of these run on their own view models, not Home's, so Home's
        // rows for them are re-read when they close.
        .sheet(isPresented: $showingLearned) {
            appState.homeGlanceRefreshToken += 1
        } content: {
            LearnedThisWeekSheet(
                viewModel: LearnedThisWeekViewModel(
                    client: appState.makeLearnedClient(),
                    memoryClient: memoryUpsertClient,
                    improvementClient: appState.makeSelfImprovementClient()
                ),
                memoryClient: memoryUpsertClient,
                spacesClient: spacesClient
            )
        }
        .sheet(isPresented: $showingBrief) {
            appState.homeGlanceRefreshToken += 1
        } content: {
            BriefView(
                viewModel: BriefViewModel(
                    client: appState.makeBriefClient(),
                    commitmentsClient: appState.makeCommitmentsClient()
                ),
                memoryClient: memoryUpsertClient,
                spacesClient: spacesClient
            )
        }
        // Read-only, so nothing on Home needs re-reading when it closes.
        .sheet(item: $pendingMeeting) { presentation in
            MeetingBriefSheet(
                viewModel: MeetingBriefViewModel(
                    eventID: presentation.id,
                    client: appState.makeMeetingBriefClient()
                ),
                memoryClient: memoryUpsertClient,
                spacesClient: spacesClient
            )
        }
        .sheet(isPresented: $showSettings) {
            settingsStartsAtDataAccess = false
            // A workflow push that arrived while Settings was up closed it and
            // parked itself here; present it now that the slot is free.
            if let memory = memoryAfterSettings {
                memoryAfterSettings = nil
                pendingMemory = memory
            }
            if learnedAfterSettings {
                learnedAfterSettings = false
                showingLearned = true
            }
            if briefAfterSettings {
                briefAfterSettings = false
                showingBrief = true
            }
            if let meeting = meetingAfterSettings {
                meetingAfterSettings = nil
                pendingMeeting = meeting
            }
            guard let presentation = workflowAfterSettings else { return }
            workflowAfterSettings = nil
            pendingWorkflow = presentation
        } content: {
            SettingsRootView(startAtDataAccess: settingsStartsAtDataAccess)
        }
        .sheet(isPresented: $showCommunity) {
            NavigationStack {
                CommunityBoardView(vm: CommunityBoardViewModel(client: appState.makeCommunityClient()))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showCommunity = false }
                        }
                    }
            }
        }
        .task {
            communityEnabled = (try? await appState.makeCommunityClient().me().enabled) ?? false
        }
        .sensoryFeedback(.selection, trigger: tabHapticTrigger)
        .sensoryFeedback(.impact(weight: .medium), trigger: quickAssistantHapticTrigger)
        .modifier(QuickAssistantCloseTriggers(
            isSheetRequested: isSheetRequested,
            deepLink: notificationRouter.pendingDeepLink,
            chatConversationID: appState.pendingChatConversationID,
            chatPrefill: appState.pendingChatPrefill,
            sheetRequestToken: appState.sheetRequestToken,
            close: closeQuickAssistant
        ))
        .captureSheet(
            isPresented: $showingIngestionCapture,
            initialMode: .files,
            requestedBatchID: ingestionBatchID
        )
        .task(id: notificationRouter.pendingDeepLink) {
            routePendingIngestion()
            routePendingConversation()
            routePendingMemory()
            routePendingLearned()
            routePendingBrief()
            routePendingMeeting()
            routePendingBrain()
        }
        .task(id: captureCoordinator?.queue == nil) {
            guard captureFailures == nil, captureCoordinator?.queue != nil else { return }
            let store = CaptureFailuresStore(
                queue: captureCoordinator?.queue,
                drainer: captureCoordinator?.drainerHandle ?? .noop
            )
            captureFailures = store
            await store.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            // Leaving the app stops the mic and speech. The card and its turn stay,
            // and if the connection dies meanwhile the card says so on return.
            if phase == .background { quickAssistant?.enterBackground() }
            if phase == .active { quickAssistant?.enterForeground() }
            // A capture can exhaust its retries while the app is backgrounded,
            // so the count is stale by the time anyone looks at it.
            guard phase == .active else { return }
            Task { await captureFailures?.refresh() }
        }
        // The shell is the one view always on screen once signed in, so the
        // rating prompt made due by a background drain is requested here.
        .reviewPromptPresenter()
        .onDisappear(perform: closeQuickAssistant)
    }

    // MARK: - Quick Assistant

    /// Every sheet this view presents, and the root paywall. Add new ones here,
    /// so the Quick Assistant card closes before they open.
    private var isSheetRequested: Bool {
        showCommandPalette
            || showSettings
            || showCommunity
            || showingLearned
            || showingBrief
            || showingIngestionCapture
            || pendingHermesRunID != nil
            || pendingWorkflow != nil
            || pendingMemory != nil
            || pendingMeeting != nil
            || appState.pendingPaywallID != nil
    }

    /// From the AI tab long-press. Does not touch `selection`, and a guided
    /// step keeps the screen to itself.
    private func openQuickAssistant() {
        guard quickAssistant == nil, guided?.activeStep == nil, !isSheetRequested else { return }
        if hapticsEnabled { quickAssistantHapticTrigger += 1 }
        // One synthesizer for the spoken reply and the voice controller, so
        // closing the card has one thing to silence.
        let synthesizer = SystemSpeechSynthesizer()
        let model = QuickAssistantModel(
            conversations: conversationsClient,
            actions: AssistantActionsHTTPClient(client: appState.makeHTTPClient()),
            settings: HybridExecutionSettingsStore(),
            synthesizer: synthesizer,
            isOnline: { appState.networkMonitor.isConnected }
        )
        model.onOpenScreen = { route in openFromQuickAssistant(route) }
        model.onAppChange = { appState.assistantChanged($0) }
        quickAssistant = QuickAssistantSession(
            model: model,
            voice: VoiceModeController(synthesizer: synthesizer),
            synthesizer: synthesizer,
            context: {
                QuickAssistantSendContext(
                    currentTab: selection.rawValue,
                    activeSpaceID: workspaceSelection.activeWorkspaceID
                )
            }
        )
    }

    /// An action's route, from the card or from a finished turn. The card closes
    /// first and the route runs on the next run loop, so a sheet is not presented
    /// during the dismissal. `.none` closes nothing.
    private func openFromQuickAssistant(_ route: QuickAssistantRoute) {
        if route == .none { return }
        closeQuickAssistant()
        open(route)
    }

    /// Goes where the assistant was asked to go, from the card or from chat.
    private func open(_ route: QuickAssistantRoute) {
        Task { @MainActor in
            switch route {
            case let .tab(tab):
                selection = tab
            case .settings:
                showSettings = true
            case .dataAccess:
                settingsStartsAtDataAccess = true
                showSettings = true
            case let .deepLink(link):
                // Routed by the same `.task(id:)` a pushed link goes through.
                notificationRouter.pendingDeepLink = link
            case let .space(id):
                // The Spaces tab pushes it once its list holds it.
                appState.pendingSpaceID = id
                selection = .workspaces
            case .none:
                break
            }
        }
    }

    /// A failed turn's recovery button, as chat's error row offers it. Settings
    /// is where an API key is added, the same place chat sends the user.
    private func openRecoveryFromQuickAssistant(_ action: ChatRecoveryAction) {
        closeQuickAssistant()
        Task { @MainActor in
            switch action {
            case .upgrade:
                appState.pendingPaywallID = PaywallPresentation(id: "default")
            case .addKey, .switchToManaged:
                showSettings = true
            }
        }
    }

    private func closeQuickAssistant() {
        quickAssistant?.close()
        quickAssistant = nil
    }

    private var quickAssistantOverlay: some View {
        ZStack {
            if let quickAssistant {
                QuickAssistantCard(
                    session: quickAssistant,
                    onClose: closeQuickAssistant,
                    onOpenChat: { conversationID in
                        closeQuickAssistant()
                        appState.openChat(conversationID: conversationID)
                    },
                    onRoute: openFromQuickAssistant,
                    onRecovery: openRecoveryFromQuickAssistant,
                    offersUpgrade: BillingService.sellsPlans(appState.billingService)
                )
                .transition(.opacity)
            }
        }
        .lvAnimation(LVMotion.standard, value: quickAssistant == nil)
    }

    // MARK: - Keyboard

    /// Destinations the palette offers. The tab titles are the ones in the tab
    /// bar, so what you type is what you see.
    static let paletteEntries: [CommandPaletteMatcher.Entry] = [
        .init(id: "tab.home", label: "Home", group: "Tabs", keywords: ["capture", "today"]),
        .init(id: "tab.workspaces", label: "Spaces", group: "Tabs", keywords: ["files", "folders", "workspace"]),
        .init(id: "tab.think", label: "AI", group: "Tabs", keywords: ["chat", "ask", "agent"]),
        .init(id: "tab.brain", label: "Brain", group: "Tabs", keywords: ["graph", "memories"]),
        .init(id: "tab.reflect", label: "Insights", group: "Tabs", keywords: ["reflect", "analytics"]),
        .init(id: "settings", label: "Settings", group: "App", keywords: ["preferences", "theme", "account"]),
    ]

    /// The Community board. Not a tab: it opens as a sheet, and only when
    /// `/v1/community/me` says the board is on.
    static let communityPaletteEntry = CommandPaletteMatcher.Entry(
        id: "community", label: "Community", group: "App", keywords: ["board", "daily post", "forum", "members"]
    )

    static func paletteEntries(communityEnabled: Bool) -> [CommandPaletteMatcher.Entry] {
        communityEnabled ? paletteEntries + [communityPaletteEntry] : paletteEntries
    }

    private func runPaletteEntry(_ entry: CommandPaletteMatcher.Entry) {
        if entry.id == "settings" {
            settingsAfterPalette = true
            return
        }
        if entry.id == Self.communityPaletteEntry.id {
            communityAfterPalette = true
            return
        }
        let raw = entry.id.replacingOccurrences(of: "tab.", with: "")
        if let tab = AppTab(rawValue: raw) {
            selection = tab
        }
    }

    /// Hardware-keyboard shortcuts. Invisible buttons, because a shortcut
    /// needs a control to hang on and the tab bar exposes none. Their titles
    /// are what the iPad shortcut overlay lists when Command is held.
    private var keyboardShortcuts: some View {
        Group {
            Button("Go to…") { showCommandPalette.toggle() }
                .keyboardShortcut("k", modifiers: .command)
            Button("Home") { selection = .home }.keyboardShortcut("1", modifiers: .command)
            Button("Spaces") { selection = .workspaces }.keyboardShortcut("2", modifiers: .command)
            Button("AI") { selection = .think }.keyboardShortcut("3", modifiers: .command)
            Button("Brain") { selection = .brain }.keyboardShortcut("4", modifiers: .command)
            Button("Insights") { selection = .reflect }.keyboardShortcut("5", modifiers: .command)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Guided start

    /// The guided-start vocabulary for the tab that is on screen. Tabs that
    /// host no guided target map to `nil`, which is what tells the overlay
    /// there is no anchor to look for rather than to reuse a stale one.
    private func guidedTab(for tab: AppTab) -> GuidedTab? {
        switch tab {
        case .home:  .home
        case .think: .chat
        default:     nil
        }
    }

    /// `.chat` is the AI tab, which is where the chat composer lives.
    private func appTab(for tab: GuidedTab) -> AppTab {
        switch tab {
        case .home: .home
        case .chat: .think
        }
    }

    /// An ingestion push carries the batch the user just started elsewhere
    /// (Hermes, the web app) and needs files for. Home owns it because the
    /// capture sheet is a Home affordance; the push is consumed here so no
    /// other surface re-presents it.
    private func routePendingIngestion() {
        guard case let .ingestion(batchID, _) = notificationRouter.pendingDeepLink else { return }
        selection = .home
        ingestionBatchID = batchID
        showingIngestionCapture = true
        _ = notificationRouter.consume()
    }

    /// Muse Stage D — a tapped proactive-chat push, a `luminavault://chat/`
    /// URL or a tap on the agent-run Live Activity. Hands the thread to the
    /// same `AppState.openChat(conversationID:)` path the inbox uses, which
    /// switches to the AI tab and pushes the conversation.
    ///
    /// Runs from `.task(id:)` rather than `onChange` so a link parked before
    /// this view existed (cold start, or a tap while signed out) is routed
    /// the moment the tab view appears, not only on the next change.
    private func routePendingConversation() {
        guard case let .conversation(id) = notificationRouter.pendingDeepLink else { return }
        _ = notificationRouter.consume()
        // A sheet would sit on top of the thread and hide it.
        showSettings = false
        appState.openChat(conversationID: id)
    }

    /// `luminavault://memory/<id>`. A sheet over whatever tab is up: a
    /// memory is something you look at and put back, not a place to go.
    /// Like a conversation link it routes from `.task(id:)`, so a link that
    /// cold-launched the app is shown once the shell exists.
    private func routePendingMemory() {
        guard case let .memory(id) = notificationRouter.pendingDeepLink else { return }
        _ = notificationRouter.consume()
        let presentation = MemoryPresentation(id: id)
        if showSettings {
            memoryAfterSettings = presentation
            showSettings = false
        } else {
            pendingMemory = presentation
        }
    }

    /// `luminavault://brain[/<node id>]`. A place to go, not a sheet: the Brain
    /// tab, on the full graph or focused on the node.
    private func routePendingBrain() {
        guard case let .brain(focus) = notificationRouter.pendingDeepLink else { return }
        _ = notificationRouter.consume()
        openBrain(focus: focus)
    }

    /// "Show in graph" on a memory.
    private func showInGraph(_ memoryID: UUID) {
        openBrain(focus: memoryID.uuidString)
    }

    /// The one way into the Brain tab. Every sheet this view presents gives
    /// way to it (sheets the Home and other tabs present close themselves, see
    /// `closesOnShowInGraph`).
    private func openBrain(focus: String?) {
        pendingMemory = nil
        showingLearned = false
        showingBrief = false
        pendingMeeting = nil
        showSettings = false
        let request = BrainEntryRequest.next(focus: focus, afterToken: brainEntryToken)
        brainEntryToken = request.token
        brainEntry = request
        selection = .brain
    }

    /// `luminavault://learned` — the weekly "What I learned" push, its
    /// Review action, or the URL. A sheet over whatever tab is up, like a
    /// memory, and routed from `.task(id:)` for the same cold-start reason.
    private func routePendingLearned() {
        guard case .learned = notificationRouter.pendingDeepLink else { return }
        _ = notificationRouter.consume()
        if showSettings {
            learnedAfterSettings = true
            showSettings = false
        } else {
            showingLearned = true
        }
    }

    /// `luminavault://brief` — the daily brief's push (a tap or its "Open"
    /// action), the link in its one-line chat message, or the URL. A sheet
    /// over whatever tab is up, routed from `.task(id:)` for the same
    /// cold-start reason as a memory.
    private func routePendingBrief() {
        guard case .brief = notificationRouter.pendingDeepLink else { return }
        _ = notificationRouter.consume()
        if showSettings {
            briefAfterSettings = true
            showSettings = false
        } else {
            showingBrief = true
        }
    }

    /// `luminavault://meeting/<eventId>` — the opt-in pre-meeting push (a
    /// tap or its "Open" action) or the URL. A sheet over whatever tab is
    /// up, routed from `.task(id:)` for the same cold-start reason as a
    /// memory.
    private func routePendingMeeting() {
        guard case let .meeting(eventID) = notificationRouter.pendingDeepLink else { return }
        _ = notificationRouter.consume()
        let presentation = MeetingPresentation(id: eventID)
        if showSettings {
            meetingAfterSettings = presentation
            showSettings = false
        } else {
            pendingMeeting = presentation
        }
    }

    // MARK: - Tabs

    /// The Home tab. Wrapped in a `NavigationStack` so a feed row can push
    /// the reader, matching how the vault's own list behaves.
    private var homeTab: some View {
        NavigationStack {
            CaptureHomeView(
                vm: CaptureHomeViewModel(
                    // Both nil until the vault is prepared; the composer
                    // disables saving in that window rather than accepting a
                    // capture it cannot store.
                    queue: captureCoordinator?.queue,
                    drainer: captureCoordinator?.drainerHandle ?? .noop,
                    vaultClient: vaultClient,
                    spacesClient: captureCoordinator?.spacesClient,
                    // Asks what a landed capture connects to.
                    memoryClient: memoryUpsertClient
                ),
                vaultClient: vaultClient,
                // The reader edits notes, so it needs the upsert face of the
                // memory API rather than the query one.
                memoryClient: memoryUpsertClient,
                captureFailures: captureFailures,
                onOpenSettings: { showSettings = true }
            )
        }
    }

    private var spacesTab: some View {
        NavigationStack {
            WorkspacesView(
                vm: SpacesViewModel(spacesClient: spacesClient),
                vaultClient: vaultClient,
                memoryClient: memoryClient,
                memoryDetailClient: memoryUpsertClient,
                uploadClient: vaultUploadClient,
                teamClient: TeamHTTPClient(client: appState.makeHTTPClient()),
                activeVaultStore: appState.activeVaultStore,
                currentUserIDProvider: { appState.currentUserId }
            )
        }
    }

    /// `ThinkWithLuminaView` owns its own `NavigationStack`.
    private var aiTab: some View {
        ThinkWithLuminaView(
            chatVM: makeChatViewModel(),
            conversationsClient: conversationsClient,
            chatExperienceClient: chatExperienceClient,
            memoClient: memoClient,
            suggestionsClient: suggestionsClient,
            vaultClient: vaultClient,
            memoryClient: memoryUpsertClient,
            vaultUploadClient: vaultUploadClient
        )
    }

    /// `BrainTabView` owns its own `NavigationStack`, and its own capture
    /// toolbar item with it — a `.toolbar` declared out here would have no
    /// bar to attach to.
    private var brainTab: some View {
        BrainTabView(
            client: brainGraphClient,
            memoryClient: memoryUpsertClient,
            knowledgeClient: KnowledgeGraphHTTPClient(client: appState.makeHTTPClient()),
            activeVault: { [store = appState.activeVaultStore] in await store.selectedVaultID() },
            entry: $brainEntry
        )
    }

    private var insightsTab: some View {
        let httpClient = appState.makeHTTPClient()
        return NavigationStack {
            InsightsTabView(
                analyticsViewModel: AnalyticsDashboardViewModel(
                    analytics: AnalyticsHTTPClient(client: httpClient),
                    insights: InsightsHTTPClient(client: httpClient)
                ),
                reflectViewModel: ReflectViewModel(vaultClient: vaultClient),
                runner: ReflectionRunner(
                    skillsClient: skillsClient,
                    vaultUploadClient: vaultUploadClient
                ),
                httpClient: httpClient,
                vaultClient: vaultClient,
                memoryClient: memoryUpsertClient
            )
            .captureToolbarItem()
        }
    }

    // MARK: - Clients

    private var spacesClient: SpacesClientProtocol {
        SpacesHTTPClient(client: appState.makeHTTPClient())
    }

    private var vaultClient: VaultClientProtocol {
        VaultHTTPClient(client: appState.makeHTTPClient())
    }

    private var memoryClient: MemoryQueryClientProtocol {
        MemoryQueryHTTPClient(client: appState.makeHTTPClient())
    }

    /// HER-107 — Conversations client wraps the shared BaseHTTPClient so
    /// streaming chat shares the bearer + 401 refresh coordinator.
    private var conversationsClient: any ConversationsClientProtocol {
        appState.makeConversationsClient()
    }

    /// HER-107 — non-streaming chat client (Hermes "fresh" mode).
    private var chatClient: any ChatClientProtocol {
        appState.makeChatClient()
    }

    private var chatExperienceClient: any ChatExperienceClientProtocol {
        ChatExperienceHTTPClient(client: appState.makeHTTPClient())
    }

    /// HER-107 — memory write-side client for long-press save-to-memory
    /// (distinct from read-side `memoryClient`, which only queries).
    private var memoryUpsertClient: any MemoryClientProtocol {
        MemoryHTTPClient(client: appState.makeHTTPClient())
    }

    /// HER-107 — persisted chat history (last 50 turns) keyed by
    /// conversation id. Shared actor lives in App Group container so the
    /// share extension can later seed conversations from outside the
    /// host app.
    private var chatHistoryStore: ChatHistoryStore {
        appState.chatHistory
    }

    private func makeChatViewModel() -> ChatViewModel {
        let settings = HybridExecutionSettingsStore()
        let executor: (any LocalChatExecuting)? = if settings.useAppleOnDeviceModel {
            makeAppleOnDeviceChatExecutor() ?? settings.configuration.map { LocalEndpointChatExecutor(configuration: $0) }
        } else {
            settings.configuration.map { LocalEndpointChatExecutor(configuration: $0) }
        }
        let cache = EncryptedLocalMemoryCache(
            fileURL: URL.applicationSupportDirectory
                .appending(path: "HybridExecution")
                .appending(path: "memories.cache"),
            keyData: KeychainService.shared.localMemoryCacheKey
        )
        let localMemorySync = LocalMemorySyncService(client: memoryUpsertClient, cache: cache)
        let viewModel = ChatViewModel(
            conversationsClient: conversationsClient,
            chatClient: chatClient,
            memoryClient: memoryUpsertClient,
            historyStore: chatHistoryStore,
            jobsClient: jobsClient,
            remindersClient: remindersClient,
            llmPreferencesClient: appState.makeLLMPreferencesClient(),
            skillsClient: skillsClient,
            localExecutor: executor,
            localMemorySync: localMemorySync,
            // Lets chat follow a turn that escalates to an agent run. Same
            // client the Agent Runs screen uses.
            runsClient: HermesRunsHTTPClient(client: appState.makeHTTPClient()),
            assistantActionsClient: AssistantActionsHTTPClient(client: appState.makeHTTPClient()),
            telemetry: AnalyticsTelemetry(),
            cloudAvailable: { appState.networkMonitor.isConnected }
        )
        viewModel.onOpenIntelligenceSettings = {
            showSettings = true
        }
        viewModel.assistantActions.onAppChange = { appState.assistantChanged($0) }
        viewModel.assistantActions.onOpenScreen = { open($0) }
        viewModel.hybridProfile = settings.profile
        viewModel.hybridLocalFallbackEnabled = settings.localFallbackEnabled
        viewModel.hybridCloudFallbackEnabled = settings.cloudFallbackEnabled
        viewModel.syncLocalConversations = settings.syncLocalConversations
        viewModel.transport = .hybrid
        return viewModel
    }

    /// `GET /v1/brain/graph`.
    private var brainGraphClient: BrainGraphClientProtocol {
        BrainGraphHTTPClient(client: appState.makeHTTPClient())
    }

    private var jobsClient: JobsClientProtocol {
        JobsHTTPClient(client: appState.makeHTTPClient())
    }

    private var remindersClient: RemindersClientProtocol {
        RemindersHTTPClient(client: appState.makeHTTPClient())
    }

    private var memoClient: MemoClientProtocol {
        MemoHTTPClient(client: appState.makeHTTPClient())
    }

    private var suggestionsClient: SuggestionsClientProtocol {
        SuggestionsHTTPClient(client: appState.makeHTTPClient())
    }

    private var skillsClient: SkillsClientProtocol {
        SkillsHTTPClient(client: appState.makeHTTPClient())
    }

    /// HER-194 — vault upload client wired so Save-to-Vault in Reflect
    /// can POST the cached rendered markdown without firing a second
    /// LLM call.
    private var vaultUploadClient: VaultUploadClientProtocol {
        VaultUploadHTTPClient(client: appState.makeHTTPClient())
    }
}

/// What closes the Quick Assistant card without a touch. Touches cannot reach
/// what is behind it, so anything opening a sheet while it is up got there
/// another way: a push or link, a hardware-keyboard shortcut, or the root
/// paywall raised by a 402 on some other request still in flight. The card's
/// own requests never raise it: their 402 shows in the card, with an Upgrade
/// button the user taps. A chat being opened is here because it would land
/// behind the card.
private struct QuickAssistantCloseTriggers: ViewModifier {
    let isSheetRequested: Bool
    let deepLink: APNSDeepLink
    let chatConversationID: UUID?
    let chatPrefill: String?
    let sheetRequestToken: Int
    let close: () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: isSheetRequested) { _, requested in
                if requested { close() }
            }
            .onChange(of: deepLink) { _, link in
                if link != .none { close() }
            }
            .onChange(of: chatConversationID) { _, id in
                if id != nil { close() }
            }
            .onChange(of: chatPrefill) { _, prefill in
                if prefill != nil { close() }
            }
            .onChange(of: sheetRequestToken) { _, _ in
                close()
            }
    }
}

/// `.sheet(item:)` fodder for a workflow run arriving by push.
private struct WorkflowPresentation: Identifiable, Equatable {
    let id: UUID
}

/// `.sheet(item:)` fodder for a memory link.
private struct MemoryPresentation: Identifiable, Equatable {
    let id: UUID
}

/// The calendar event a `luminavault://meeting/<id>` link names.
private struct MeetingPresentation: Identifiable, Equatable {
    let id: UUID
}

/// The bar collapses as you scroll down on iOS 26; earlier releases keep it
/// fixed, which is their own native behaviour.
private struct TabBarMinimizeOnScrollDown: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
    }
}
