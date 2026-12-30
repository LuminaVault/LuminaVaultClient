// LuminaVaultClient/LuminaVaultClient/Features/Settings/SettingsRootView.swift
//
// HER-212 / HER-303 — Settings root index. Cinematic hero band +
// reusable `LVSectionCard` + `LVSettingsRow` components. Visual
// rebuild only; every destination view and the trial banner stay
// exactly where they were.

import SwiftData
import SwiftUI

struct SettingsRootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.lvPalette) private var palette
    /// Settings is a sheet from Home rather than a tab, so it closes itself.
    @Environment(\.dismiss) private var dismiss
    @Environment(\.captureCoordinator) private var captureCoordinator
    /// Settings › "Show me around". Supplied by `MainTabView`; `nil` when no
    /// shell is hosting, which is when the row has nothing to reopen.
    @Environment(\.lvReopenGuidedStart) private var reopenGuidedStart
    /// Opens with Data Access already pushed: where a Quick Assistant permission
    /// card sends you. The same screen the "Data Access" row opens.
    @State private var showingDataAccess: Bool
    /// The server decides this from the account's plan. Off until it answers.
    @State private var canBuildWorkflows = false
    /// From `GET /v1/community/me`. The row is absent while the board is off.
    @State private var communityEnabled = false
    @State private var signOut: SignOutViewModel?

    /// `startAtDataAccess` seeds the push once, when the view is created. It is not
    /// re-applied from `.task` or `.onAppear`: those run again when the root
    /// reappears on Back, which would push Data Access again and trap the user in it.
    init(startAtDataAccess: Bool = false) {
        _showingDataAccess = State(initialValue: startAtDataAccess)
    }

    var body: some View {
        NavigationStack {
            // No local backdrop: `.lvBackground()` below owns the base fill and
            // the aurora washes. This ZStack used to open with an opaque
            // `Color.black` plus two hand-rolled radial gradients duplicating
            // that modifier — which occluded `lvBackground` entirely and left
            // Light mode as dark text on black.
            ZStack(alignment: .top) {
                ScrollView {
                    VStack(spacing: LVSpacing.xl) {
                        SettingsHeroBand()

                        // HER-211 — trial countdown banner.
                        TrialCountdownBanner()

                        // ─────────────────────────────────────────────────────
                        // Daily controls (task-based). The unified Connections
                        // hub, Appearance, Chat, and Diagnostics lead; the
                        // feature-catalog of advanced setup sits underneath.
                        // ─────────────────────────────────────────────────────

                        // The prompts ask a Hermes server to do the setup.
                        if ShippedFeatures.hermesAgents || reopenGuidedStart != nil {
                            LVSectionCard(ShippedFeatures.hermesAgents ? "Setup with Lumina" : "Get started") {
                                if ShippedFeatures.hermesAgents {
                                    SetupWithLuminaSection(onSend: {})
                                }
                                // "Get started with Hermie" again. Clearing the
                                // dismissal, going back to Home and closing this
                                // sheet are one action from here; the shell owns
                                // the first two because it owns the tab and the
                                // coordinator. Hidden when no shell is hosting.
                                if let reopenGuidedStart {
                                    if ShippedFeatures.hermesAgents {
                                        LVSettingsDivider()
                                    }
                                    LVSettingsButtonRow("Show me around", icon: .wandSparkle) {
                                        reopenGuidedStart()
                                        dismiss()
                                    }
                                }
                            }
                        }

                        LVSectionCard("Connections") {
                            LVSettingsRow(
                                "Connections",
                                icon: .linkCircle,
                                trailing: { ConnectionsRootBadge(client: connectionsClient) },
                                destination: {
                                    ConnectionsHubView(
                                        client: connectionsClient,
                                        destination: connectionDestination
                                    )
                                }
                            )
                        }

                        // The board's other way in, Home's Daily Post row,
                        // is absent until the day's post is out.
                        if communityEnabled {
                            LVSectionCard("Community") {
                                LVSettingsRow(
                                    "Community",
                                    subtitle: "Read, post, report and block.",
                                    icon: .bubbleLeftAndBubbleRight
                                ) {
                                    CommunityBoardView(
                                        vm: CommunityBoardViewModel(client: appState.makeCommunityClient())
                                    )
                                }
                            }
                        }

                        // HER-255 — Theme + light/dark switch
                        LVSectionCard("Appearance") {
                            LVAppearanceSection()
                        }

                        LVSectionCard("Chat") {
                            LVSettingsRow("Chat Preferences", icon: .bubbleLeftAndTextBubbleRight) {
                                ChatPreferencesPaneView(client: chatExperienceClient)
                            }
                        }

                        LVSectionCard("Diagnostics") {
                            LVSettingsRow("View Logs", icon: .shieldBrain) {
                                HermesDiagnosticsView(
                                    llmClient: llmPreferencesClient,
                                    providersClient: providersClient,
                                    integrationsClient: integrationsClient,
                                    settingsClient: settingsClient
                                )
                            }
                            LVSettingsDivider()
                            LVSettingsRow("Test Connections", icon: .network) {
                                ConnectionsHubView(
                                    client: connectionsClient,
                                    automaticallyTest: true,
                                    destination: connectionDestination
                                )
                            }
                        }

                        // ─────────────────────────────────────────────────────
                        // Advanced setup (the deeper layer).
                        // ─────────────────────────────────────────────────────

                        Text("Advanced")
                            .lvFont(.subtitle)
                            .foregroundStyle(palette.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, LVSpacing.sm)

                        // Phase 1 — post-onboarding SOUL.md personality editor.
                        // Phase 2 — direct memory browse/edit/delete.
                        LVSectionCard("Your Agent") {
                            AgentStatusRow(client: homeSummaryClient)
                            LVSettingsDivider()
                            LVSettingsRow("Personality", icon: .brainHeadProfile) {
                                SoulEditorView(client: soulClient, capabilities: hermesCapabilitiesClient)
                            }
                            LVSettingsDivider()
                            LVSettingsRow("Memories", icon: .brain) {
                                MemoryBrowserView(
                                    client: memoryClient,
                                    routerClient: appState.makeRouterClient(),
                                    conversationsClient: appState.makeConversationsClient(),
                                    spotlight: appState.spotlightIndexer,
                                    spacesClient: SpacesHTTPClient(client: appState.makeHTTPClient())
                                )
                            }
                            LVSettingsDivider()
                            LVSettingsRow("Self-Improvement", icon: .sparkles) {
                                SelfImprovementView(
                                    viewModel: SelfImprovementViewModel(client: selfImprovementClient)
                                )
                            }
                        }

                        LVSectionCard("Account & Data") {
                            LVSettingsRow("Sync & Backup", icon: .arrowTriangle2Circlepath) {
                                SyncBackupView()
                                    .modelContainer(appState.modelContainer)
                            }
                            LVSettingsDivider()
                            LVSettingsRow("Privacy & Data", icon: .lockShield) {
                                PrivacyDataView(
                                    viewModel: PrivacyDataViewModel(
                                        vaultClient: vaultClient,
                                        accountClient: accountClient,
                                        appState: appState,
                                        clearDevice: { [queue = captureCoordinator?.queue, account = appState.captureAccount] in
                                            await LocalAccountData.clear(queue: queue, account: account)
                                        }
                                    ),
                                    securityViewModel: SecuritySettingsViewModel(keychain: appState.keychain),
                                    driveBackupViewModel: DriveBackupViewModel(
                                        client: DriveBackupHTTPClient(client: appState.makeHTTPClient())
                                    )
                                )
                            }
                            LVSettingsDivider()
                            LVSettingsRow("Account Privacy", icon: .lockShield) {
                                accountPrivacyDestination
                            }
                            LVSettingsDivider()
                            LVSettingsRow("Passkeys", icon: .keyFill) {
                                passkeysDestination
                            }
                            LVSettingsDivider()
                            // Apple Ecosystem Integration P0 — per-domain data-access consent.
                            LVSettingsRow("Data Access", icon: .lockShield) {
                                dataAccessView
                            }
                        }

                        // The individual connection setup screens. The unified
                        // "Connections" hub above routes here too (via actionHint);
                        // these direct rows stay for power users.
                        LVSectionCard("Manage Connections") {
                            LVSettingsRow("Linked Accounts", icon: .linkCircle) {
                                LinkedAccountsView(
                                    client: integrationsClient,
                                    baseHTTPClient: appState.makeHTTPClient()
                                )
                            }
                            LVSettingsDivider()
                            // HER-300/5 — renamed from "LLM Providers". The
                            // destination is now the Intelligence pane (Managed
                            // vs BYOK toggle + primary/fallback editor + nested
                            // "Manage API Keys" link into ProvidersPaneView).
                            LVSettingsRow("Intelligence", icon: .brain) {
                                LLMPreferencesPaneView(
                                    client: llmPreferencesClient,
                                    providersClient: providersClient,
                                    routerClient: routerClient,
                                    hybridClient: chatExperienceClient
                                )
                            }
                            LVSettingsDivider()
                            // HER-218 — "Bring Your Own Hermes". Promoted from
                            // System & Advanced so the Managed-vs-connect-your-own
                            // choice sits next to Intelligence. Renamed from
                            // "Hermes Gateway" to disambiguate from the HER-241
                            // "Messaging Gateways" pane below.
                            if ShippedFeatures.bringYourOwnHermes {
                                LVSettingsRow("Hermes Server", icon: .network) {
                                    HermesGatewayPaneView(
                                        client: settingsClient,
                                        mirror: HermesMirrorHTTPClient(client: appState.makeHTTPClient())
                                    )
                                }
                                LVSettingsDivider()
                            }
                            // Named for what the user gets, not for the key it
                            // issues. App Store copy: no third-party names here.
                            LVSettingsRow(
                                "Connect your AI assistant",
                                subtitle: "Ask your AI assistant about your vault.",
                                icon: .keyFill
                            ) {
                                AgentConnectionsView(
                                    client: AgentConnectionsHTTPClient(client: appState.makeHTTPClient())
                                )
                            }
                            LVSettingsDivider()
                            // Nous Subscription Integration — connect a personal
                            // Nous Portal subscription (OAuth device-code) so
                            // Hermes runs on the user's own credits.
                            if ShippedFeatures.subscriptionLinking {
                                LVSettingsRow("Connect Nous Account", icon: .sparkles) {
                                    NousAccountView(client: integrationsClient)
                                }
                                LVSettingsDivider()
                            }
                            // HER-43 — declarative plugin store (connectors, …).
                            LVSettingsRow("Plugins", icon: .puzzlepieceExtension) {
                                PluginStoreView(client: pluginsClient)
                            }
                            LVSettingsDivider()
                            // Import an Obsidian/Hermes vault folder → Spaces +
                            // Brain graph + grounding (POST /v1/import/vault-bulk).
                            LVSettingsRow("Import Vault", icon: .trayAndArrowDown) {
                                VaultImportView(client: VaultImportHTTPClient(client: appState.makeHTTPClient()))
                            }
                            if ShippedFeatures.hermesAgents {
                                LVSettingsDivider()
                                LVSettingsRow("Artifacts", icon: .photoOnRectangleAngled) {
                                    ArtifactsGalleryView(
                                        vm: ArtifactsGalleryViewModel(
                                            client: HermesArtifactsHTTPClient(client: appState.makeHTTPClient())
                                        )
                                    )
                                }
                                LVSettingsDivider()
                                // Read-only views of the agent's checkout. Sits
                                // beside the other Hermes surfaces because that is
                                // where someone goes to look at their own agent.
                                LVSettingsRow("Code", icon: .folder) {
                                    WorkspaceView(
                                        client: HermesWorkspaceHTTPClient(client: appState.makeHTTPClient())
                                    )
                                }
                            }
                            if ShippedFeatures.hermesJobs || ShippedFeatures.messagingGateways {
                                LVSettingsDivider()
                            }
                            // Phase 2 — full control of the cron jobs on the
                            // user's own Hermes, plus the runs LuminaVault has
                            // collected from them.
                            if ShippedFeatures.hermesJobs {
                                LVSettingsRow("Hermes Jobs", icon: .clockBadgeCheckmark) {
                                    HermesMirrorJobsView(
                                        vm: HermesMirrorJobsListViewModel(client: hermesMirrorJobsClient),
                                        client: hermesMirrorJobsClient
                                    )
                                }
                            }
                            if ShippedFeatures.hermesJobs && ShippedFeatures.messagingGateways {
                                LVSettingsDivider()
                            }
                            // HER-241 — messaging gateways (Discord/Slack/…). A
                            // connection, so it lives here rather than System.
                            if ShippedFeatures.messagingGateways {
                                LVSettingsRow("Messaging Gateways", icon: .bubbleLeftAndBubbleRight) {
                                    HermesGatewaysPaneView(client: hermesGatewaysClient)
                                }
                            }
                        }

                        LVSectionCard("Automation & Alerts") {
                            // Phase 1 — runs started with "Run as agent", plus
                            // any still waiting on a tool-call approval.
                            if ShippedFeatures.hermesAgents {
                                LVSettingsRow("Agent Runs", icon: .boltHorizontal) {
                                    HermesRunsListView(
                                        vm: HermesRunsListViewModel(client: hermesRunsClient),
                                        client: hermesRunsClient
                                    )
                                }
                                LVSettingsDivider()
                            }
                            LVSettingsRow("Skills", icon: .sparkles) {
                                SkillsHubView(
                                    vm: SkillsHubViewModel(client: skillsClient),
                                    detailClient: skillsClient,
                                    improvementClient: selfImprovementClient
                                )
                            }
                            LVSettingsDivider()
                            LVSettingsRow("Automations", icon: .clockBadgeCheckmark) {
                                AutomationsView(vm: AutomationsViewModel(client: skillsClient))
                            }
                            LVSettingsDivider()
                            // Workflow runs and gateway jobs: running, queued,
                            // done, failed. Web has had this at /tasks.
                            LVSettingsRow("Tasks", icon: .listBulletRectangle) {
                                TasksListView(
                                    vm: TasksListViewModel(client: TasksHTTPClient(client: appState.makeHTTPClient()))
                                )
                            }
                            LVSettingsDivider()
                            // The Kanban board; a card can be promoted to a
                            // scheduled job. Web has it at /teams/boards.
                            LVSettingsRow("Boards", icon: .rectangleSplit3x1) {
                                KanbanEntryView(client: KanbanHTTPClient(client: appState.makeHTTPClient()))
                            }
                            LVSettingsDivider()
                            // Studio is not a tab. It is where the automations
                            // above are built and watched, so it lives beside
                            // them; the subtitle names what it holds. Hidden for
                            // an account that cannot build one or buy a plan that can.
                            if canBuildWorkflows || sellsPlans {
                                LVSettingsRow(
                                    "Studio",
                                    icon: .wandSparkle,
                                    trailing: {
                                        Text("Workflows")
                                            .lvFont(.caption)
                                            .foregroundStyle(palette.textSecondary)
                                    },
                                    destination: {
                                        WorkflowListView(
                                            client: workflowsClient,
                                            memoryClient: memoryClient,
                                            sellsPlans: sellsPlans
                                        )
                                    }
                                )
                                LVSettingsDivider()
                            }
                            LVSettingsRow("Notifications", icon: .bellBadge) {
                                NotificationsPaneView(
                                    vm: NotificationsPaneViewModel(
                                        client: apnsPrefsClient,
                                        calendarReadiness: LiveCalendarSyncReadiness(
                                            consentClient: AppleConsentHTTPClient(client: appState.makeHTTPClient())
                                        )
                                    ),
                                    dataAccess: { dataAccessView }
                                )
                            }
                        }

                        LVSectionCard("App") {
                            LVSettingsRow(
                                sellsPlans ? "Subscription" : "Usage",
                                icon: .creditcard
                            ) {
                                SubscriptionView()
                            }
                            LVSettingsDivider()
                            LVSettingsRow("About LuminaVault", icon: .infoCircle) {
                                AboutView()
                            }
                        }

                        LVSectionCard("System & Advanced") {
                            LVSettingsRow("Server Connection", icon: .serverRack) {
                                ServerConnectionView(vm: ServerConnectionViewModel(soulClient: soulClient))
                            }
                            LVSettingsDivider()
                            // HER-330 — owner-only Hermes self-update.
                            if ShippedFeatures.hermesAgents {
                                LVSettingsRow("Update Hermes", icon: .trayAndArrowDown) {
                                    HermesUpdateView(client: systemHermesClient)
                                }
                                LVSettingsDivider()
                            }
                            // HER — approve a browser session for the web dashboard
                            // by scanning the QR shown on the LuminaVault website.
                            LVSettingsRow("Approve Web Sign-In", icon: .door) {
                                WebSignInApprovalView(client: appState.makeHTTPClient())
                            }
                            // HER-300/5 — "Model Preferences" was folded into
                            // the new "Intelligence" row under Connections.
                        }

                        LVSectionCard("Session") {
                            LVSettingsButtonRow("Sign out", icon: .personCircleFill) {
                                Task { await askToSignOut() }
                            }
                        }
                    }
                    .padding(.horizontal, LVSpacing.lg)
                    .padding(.top, LVSpacing.xl)
                    .padding(.bottom, LVSpacing.hero + LVSpacing.xxl)
                }
            }
            .lvBackground()
            .navigationTitle("Settings")
            .task {
                if let limits = try? await workflowsClient.limits() { canBuildWorkflows = limits.canAuthor }
            }
            .task {
                communityEnabled = (try? await appState.makeCommunityClient().me().enabled) ?? false
            }
            .navigationBarTitleDisplayMode(.inline)
            .alert(
                "Sign out?",
                isPresented: Binding(get: { signOut?.isAsking ?? false }, set: { signOut?.isAsking = $0 }),
                presenting: signOut
            ) { model in
                Button("Sign out", role: .destructive) { Task { await model.confirm() } }
                Button("Cancel", role: .cancel) {}
            } message: { model in
                Text(model.message)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(isPresented: $showingDataAccess) { dataAccessView }
        }
    }

    private func askToSignOut() async {
        let model = SignOutViewModel(
            queue: captureCoordinator?.queue,
            account: appState.captureAccount,
            signOut: { [appState] in await appState.signOut() },
        )
        signOut = model
        await model.ask()
    }

    // MARK: - Client wiring (mirrors MainTabView's per-tab factories)

    /// Backs the read-only agent status row above the Your Agent rows.
    private var homeSummaryClient: any HomeSummaryClientProtocol {
        HomeSummaryHTTPClient(client: appState.makeHTTPClient())
    }

    private var apnsPrefsClient: any APNSPrefsClientProtocol {
        APNSPrefsHTTPClient(client: appState.makeHTTPClient())
    }

    /// Apple Ecosystem Integration P0 — per-domain data-access consent. Its
    /// own row, and where Notifications › Meeting briefs sends you to turn
    /// calendar sync on.
    private var dataAccessView: DataAccessView {
        DataAccessView(
            vm: DataAccessViewModel(
                client: AppleConsentHTTPClient(client: appState.makeHTTPClient())
            ),
            locationClient: LastKnownLocationHTTPClient(client: appState.makeHTTPClient())
        )
    }

    /// Phase 1 — `/v1/hermes/runs`.
    private var hermesRunsClient: any HermesRunsClientProtocol {
        HermesRunsHTTPClient(client: appState.makeHTTPClient())
    }

    private var sellsPlans: Bool { BillingService.sellsPlans(appState.billingService) }

    /// Studio — `/v1/workflows`.
    private var workflowsClient: any WorkflowsClientProtocol {
        WorkflowsHTTPClient(client: appState.makeHTTPClient())
    }

    /// Phase 2 — `/v1/hermes/mirror/jobs`.
    private var hermesMirrorJobsClient: any HermesMirrorJobsClientProtocol {
        HermesMirrorJobsHTTPClient(client: appState.makeHTTPClient())
    }

    /// HER-330 — owner-only Hermes self-update client.
    private var systemHermesClient: SystemHermesHTTPClient {
        SystemHermesHTTPClient(client: appState.makeHTTPClient())
    }

    private var skillsClient: any SkillsClientProtocol {
        SkillsHTTPClient(client: appState.makeHTTPClient())
    }

    private var selfImprovementClient: any SelfImprovementClientProtocol {
        SelfImprovementHTTPClient(client: appState.makeHTTPClient())
    }

    private var soulClient: any SoulClientProtocol {
        SoulHTTPClient(client: appState.makeHTTPClient())
    }

    private var hermesCapabilitiesClient: any HermesCapabilitiesClientProtocol {
        HermesCapabilitiesHTTPClient(client: appState.makeHTTPClient())
    }

    private var memoryClient: any MemoryClientProtocol {
        MemoryHTTPClient(client: appState.makeHTTPClient())
    }

    private var vaultClient: any VaultClientProtocol {
        VaultHTTPClient(client: appState.makeHTTPClient())
    }

    private var accountClient: any AccountClientProtocol {
        AccountHTTPClient(client: appState.makeHTTPClient())
    }

    private var accountPrivacyDestination: some View {
        AccountPrivacyView(
            viewModel: AccountPrivacyViewModel(
                authClient: AuthHTTPClient(client: appState.makeHTTPClient())
            )
        )
    }

    private var passkeysDestination: some View {
        let authClient = AuthHTTPClient(client: appState.makeHTTPClient())
        return PasskeysPaneView(
            vm: PasskeysPaneViewModel(
                authClient: authClient,
                authViewModel: AuthViewModel(
                    authClient: authClient,
                    appState: appState,
                    passkeyService: passkeyService
                )
            )
        )
    }

    private var passkeyService: (any PasskeyServiceProtocol)? {
        Config.webAuthnRelyingPartyID.map {
            PasskeyService(relyingPartyIdentifier: $0)
        }
    }

    private var settingsClient: any SettingsClientProtocol {
        SettingsHTTPClient(client: appState.makeHTTPClient())
    }

    private var integrationsClient: any IntegrationsClientProtocol {
        IntegrationsHTTPClient(client: appState.makeHTTPClient())
    }

    /// HER-252 — per-user LLM provider credentials + routing preferences.
    private var providersClient: any ProvidersClientProtocol {
        ProvidersHTTPClient(client: appState.makeHTTPClient())
    }

    private var llmPreferencesClient: any LLMPreferencesClientProtocol {
        LLMPreferencesHTTPClient(client: appState.makeHTTPClient())
    }

    private var routerClient: any RouterClientProtocol {
        RouterHTTPClient(client: appState.makeHTTPClient())
    }

    private var chatExperienceClient: any ChatExperienceClientProtocol {
        ChatExperienceHTTPClient(client: appState.makeHTTPClient())
    }

    private var connectionsClient: any ConnectionsClientProtocol {
        ConnectionsHTTPClient(client: appState.makeHTTPClient())
    }

    /// HER-241 — per-user Hermes messaging gateway configurator.
    private var hermesGatewaysClient: any HermesGatewaysClientProtocol {
        HermesGatewaysHTTPClient(client: appState.makeHTTPClient())
    }

    /// HER-43 — declarative plugin foundation (catalog + installs + sync).
    private var pluginsClient: any PluginsClientProtocol {
        PluginsHTTPClient(client: appState.makeHTTPClient())
    }

    private func connectionDestination(_ connection: ConnectionSummaryDTO) -> AnyView {
        switch connection.actionHint {
        case .configureProvider?:
            return AnyView(LLMPreferencesPaneView(
                client: llmPreferencesClient,
                providersClient: providersClient,
                routerClient: routerClient,
                hybridClient: chatExperienceClient
            ))
        case .configureHermes?:
            return AnyView(HermesGatewayPaneView(
                client: settingsClient,
                mirror: HermesMirrorHTTPClient(client: appState.makeHTTPClient())
            ))
        case .configureGateway?:
            return AnyView(HermesGatewaysPaneView(client: hermesGatewaysClient))
        case .connectAccount?:
            if connection.id == "nous:portal" {
                return AnyView(NousAccountView(client: integrationsClient))
            }
            return AnyView(LinkedAccountsView(
                client: integrationsClient,
                baseHTTPClient: appState.makeHTTPClient()
            ))
        case .openPlugin?:
            return AnyView(PluginStoreView(client: pluginsClient))
        case .openServerSettings?:
            return AnyView(ServerConnectionView(vm: ServerConnectionViewModel(soulClient: soulClient)))
        case .viewDiagnostics?, .none:
            return AnyView(HermesDiagnosticsView(
                llmClient: llmPreferencesClient,
                providersClient: providersClient,
                integrationsClient: integrationsClient,
                settingsClient: settingsClient
            ))
        }
    }
}
