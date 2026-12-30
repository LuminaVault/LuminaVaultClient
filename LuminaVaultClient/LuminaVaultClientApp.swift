// LuminaVaultClient/LuminaVaultClient/LuminaVaultClientApp.swift
import SwiftUI
import Sentry

import AuthenticationServices
import GoogleSignIn
import PostHog
import RevenueCat

// PostHog: resolves POSTHOG_PROJECT_TOKEN / POSTHOG_HOST at runtime.
//
// HER-242 — production builds installed via TestFlight / Ad-Hoc don't see
// the Xcode scheme env vars (those only flow when launched by the Xcode
// debugger). The previous implementation fatalError'd on init and crashed
// the app on every cold launch in production. Resolution order is now:
//   1. `Bundle.main` Info.plist (set via `INFOPLIST_KEY_*` build settings
//      or xcconfig — preferred path for prod).
//   2. `ProcessInfo.environment` (scheme env vars — local dev keeps
//      working unchanged).
//   3. Compile-time defaults — the PostHog project token is a public
//      identifier (used by every client; documented as embeddable), so
//      shipping it in source is intentional and matches what was already
//      committed to the scheme files.
// If every source is empty, PostHog is left uninitialized rather than
// crashing — Sentry still captures and the app boots.
enum PostHogEnv: String {
    case projectToken = "POSTHOG_PROJECT_TOKEN"
    case host = "POSTHOG_HOST"

    var value: String? {
        if let v = Bundle.main.object(forInfoDictionaryKey: rawValue) as? String,
           !v.isEmpty {
            return v
        }
        if let v = ProcessInfo.processInfo.environment[rawValue], !v.isEmpty {
            return v
        }
        return Self.defaults[rawValue]
    }

    private static let defaults: [String: String] = [
        "POSTHOG_PROJECT_TOKEN": "phc_qHfAXXGQairNucPjrppE2i9i3bf2Hqvyi3UcG9z7jCNN",
        "POSTHOG_HOST": "https://eu.i.posthog.com",
    ]
}

@main
struct LuminaVaultClientApp: App {
    @UIApplicationDelegateAdaptor(NotificationsAppDelegate.self) private var appDelegate
    @State private var appState = AppState()
    /// A pairing scanned from the web sign-in QR, waiting to be confirmed.
    @State private var pendingPairing: PendingPairingApproval?
    @State private var theme = LVThemeManager()
    @State private var notificationRouter = NotificationRouter()
    @State private var workspaceSelection = WorkspaceSelection()
    @State private var showSplash = true
    @State private var biometricChecked = false
    @State private var biometricUnlockFailed = false
    @State private var biometricAuthenticating = false
    @State private var captureCoordinator: CaptureCoordinator?
    @AppStorage("hasSeenGetStarted") private var hasSeenGetStarted = false
    // HER-287 — local flag for the conversion-funnel completion. Sits
    // between vault-create and SOUL quiz. UserDefaults-backed so the
    // user only sees it once across reinstalls only if the device-id
    // store gets wiped (per-install scope is good enough for v1).
    @AppStorage("hasSeenConversionFunnel") private var hasSeenConversionFunnel = false
    // HER-219 — local gate for the optional BYO-Hermes prompt. Sits at the
    // end of the onboarding ladder (after the brain choice, before the main
    // shell). No server latch: the step is idempotent and re-running it is
    // harmless, so per-install scope is good enough.
    @AppStorage("hasSeenBYOHermesPrompt") private var hasSeenBYOHermesPrompt = false
    /// App Review 5.1.2(i): the AI data-sharing disclosure version the user
    /// accepted (`AIDataConsentView`). Below `AIDataConsent.currentVersion`
    /// gates every signed-in screen.
    @AppStorage(AIDataConsent.storageKey) private var aiDataConsentVersion = 0
    // HER-300 — local latch for Choose-Your-Brain. Server PATCH is
    // best-effort; if it fails, this flag still clears the gate so
    // "Select Default" can enter the app on the existing managed
    // OpenRouter setup without trapping the user.
    @AppStorage("hasCompletedBrainChoice") private var hasCompletedBrainChoice = false
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Skip analytics + crash-reporter bootstrap under the XCTest host.
        // The unit-test target loads the app as its `TEST_HOST`, so this
        // `init()` runs during `xcodebuild test`. Booting Sentry (crash
        // handler + sampling profiler) *and* PostHog (which bundles
        // `PHPLCrashReporter`) inside the test runner makes both install
        // signal / Mach exception handlers; across xcodebuild's per-suite
        // host relaunches they double-free ("pointer being freed was not
        // allocated") and abort the whole test run. None of these SDKs are
        // exercised by the unit tests, so skip them entirely under XCTest.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }
        #if DEBUG
        // UI tests of the Brain screen run on a stubbed client: no SDKs.
        if BrainUITestScenario.launched != nil {
            return
        }
        #endif

        SentrySDK.start { options in
            // No hardcoded fallback: a missing SENTRY_DSN disables the SDK
            // instead of shipping crashes to a baked-in project.
            options.dsn = Config.sentryDSN
            if let environment = Config.sentryEnvironment {
                options.environment = environment
            }

            // Audit CS1 — do NOT auto-collect user IP / PII. Given the tenant-data
            // sensitivity, don't ship IP addresses to Sentry unless it's an explicit,
            // disclosed product decision.
            // https://docs.sentry.io/platforms/apple/data-management/data-collected/
            options.sendDefaultPii = false

            // Set tracesSampleRate to 1.0 to capture 100% of transactions for performance monitoring.
            // We recommend adjusting this value in production.
            options.tracesSampleRate = 1.0

            // Configure profiling. Visit https://docs.sentry.io/platforms/apple/profiling/ to learn more.
            options.configureProfiling = {
                $0.sessionSampleRate = 1.0 // We recommend adjusting this value in production.
                $0.lifecycle = .trace
            }

            // Uncomment the following lines to add more data to your events
            // options.attachScreenshot = true // This adds a screenshot to the error events
            // options.attachViewHierarchy = true // This adds the view hierarchy to the error events
            
            // Enable experimental logging features
            options.experimental.enableLogs = true
        }
        if let clientID = Bundle.main.object(forInfoDictionaryKey: "GIDClientID") as? String,
           !clientID.isEmpty {
            GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
        }
        // PostHog: initialize analytics SDK only when both config values
        // resolve. HER-242 — never crash on missing config in production;
        // surface the gap to Sentry instead and continue booting.
        if let token = PostHogEnv.projectToken.value,
           let host = PostHogEnv.host.value {
            let config = PostHogConfig(apiKey: token, host: host)
            config.captureApplicationLifecycleEvents = true
            PostHogSDK.shared.setup(config)
        } else {
            SentrySDK.capture(message: "PostHog config missing — analytics disabled for this launch")
        }

        // HER-185 — RevenueCat SDK. Soft failure on missing key (paywall
        // ticket renders gracefully; server-truth billing still flows
        // via /v1/auth/me/billing).
        if let rcKey = Config.revenueCatPublicKey {
            #if DEBUG
            Purchases.logLevel = .info
            #else
            Purchases.logLevel = .warn
            #endif
            Purchases.configure(with: Configuration.Builder(withAPIKey: rcKey).build())
        } else {
            SentrySDK.capture(message: "RevenueCat key missing — billing disabled for this launch")
        }

        // HER-39: register BGTaskScheduler identifiers before any scene
        // activates. Must happen synchronously from `init` so the system
        // can resolve the identifiers during scene setup.
        BackgroundSyncRegistrar.register()
    }

    private var authClient: AuthHTTPClient {
        AuthHTTPClient(client: appState.makeHTTPClient())
    }

    private func makeAuthViewModel() -> AuthViewModel {
        AuthViewModel(
            authClient: authClient,
            appState: appState,
            appleService: AppleSignInService(),
            googleService: GoogleSignInService(),
            xService: XSignInService(),
            passkeyService: Config.webAuthnRelyingPartyID.map {
                PasskeyService(relyingPartyIdentifier: $0)
            }
        )
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if showSplash {
                    LVSplashView()
                        .transition(.opacity)
                } else {
                    Group {
                        if biometricUnlockFailed && appState.needsBiometricUnlock {
                            BiometricUnlockView(
                                isAuthenticating: biometricAuthenticating,
                                retry: {
                                    Task { await runBiometricUnlock() }
                                },
                                signInInstead: {
                                    Task { await clearStoredSessionForSignIn() }
                                }
                            )
                        } else if appState.isAuthenticated
                                    && aiDataConsentVersion < AIDataConsent.currentVersion {
                            // App Review 5.1.2(i): ask before any vault data
                            // reaches an AI provider. First post-auth step,
                            // ahead of vault creation.
                            AIDataConsentView(
                                onAccept: { aiDataConsentVersion = AIDataConsent.currentVersion },
                                onDecline: { Task { await appState.signOut() } }
                            )
                        } else if appState.isAuthenticated {
                            // HER-35: gate the home tab behind the explicit
                            // "Create My Vault" handshake. Legacy users
                            // (M37 backfill) skip this branch because the
                            // server starts them at vaultInitialized=true.
                            if appState.vaultInitialized {
                                // HER-287 — conversion-funnel questionnaire
                                // gates between vault-create and SOUL quiz.
                                // Local-only flag (no server latch);
                                // running it again is harmless if a user
                                // ever resets defaults.
                                let needsConversionFunnel = !hasSeenConversionFunnel
                                // HER-100: gate the main shell behind the
                                // SOUL.md 5-step quiz. We only require
                                // completion when the server's onboarding
                                // ladder has loaded AND reports
                                // `soulConfiguredCompleted == false`. A
                                // nil ladder (cold-launch race, network
                                // failure) defaults to showing the main
                                // shell so the user is never locked out;
                                // the next foreground re-attempts the
                                // load and gates if appropriate.
                                let needsSoulQuiz = appState.onboardingState?.soulConfiguredCompleted == false
                                if needsConversionFunnel {
                                    ConversionFunnelContainer { summary in
                                        // HER-287 → HER-211 handoff: flip
                                        // the local flag so the funnel
                                        // never re-presents, then trigger
                                        // the universal root paywall.
                                        //
                                        // HER-295 — emit the funnel
                                        // completion + paywall-shown
                                        // events so the PostHog funnel
                                        // chart closes out with the same
                                        // distinct_id PostHog already
                                        // bound via `identify` in
                                        // AppState.handleAuthSuccess.
                                        let telemetry = ConversionFunnelTelemetry()
                                        telemetry.completed(summary: summary)
                                        hasSeenConversionFunnel = true
                                        // 1.0: nothing is on sale while billing
                                        // enforcement is off (infra #637), so the
                                        // funnel ends at Home, not at a paywall
                                        // App Review would test (3.1.2).
                                        if appState.billingService?.enforcementEnabled == true {
                                            let paywallID = "default"
                                            appState.pendingPaywallID = PaywallPresentation(id: paywallID)
                                            telemetry.paywallShown(paywallID: paywallID)
                                        }
                                    }
                                } else if needsSoulQuiz {
                                    SoulQuizContainerView(
                                        state: SoulQuizState(userId: appState.currentUserId),
                                        soulClient: appState.makeSoulClient(),
                                        onboardingClient: appState.makeOnboardingClient()
                                    ) { updated in
                                        appState.onboardingState = updated
                                        // HER-214 (per ticket) — the UN-authorization
                                        // prompt lands AFTER the SOUL quiz, BEFORE
                                        // the main app shell takes over. Fire-and-
                                        // forget: granted permission flows through
                                        // `NotificationsAppDelegate` →
                                        // `deviceRegistration.register(tokenHex:)`
                                        // so the POST happens automatically.
                                        Task {
                                            await appDelegate.requestAuthorizationAndRegister()
                                            if let hex = appDelegate.deviceTokenHex {
                                                await appState.deviceRegistration.register(tokenHex: hex)
                                            }
                                        }
                                    }
                                } else if !(appState.onboardingState?.brainConfiguredCompleted == true
                                            || hasCompletedBrainChoice) {
                                    // HER-300 ticket 4 — brain-choice gate sits
                                    // AFTER the SOUL quiz and BEFORE the main
                                    // shell. Select Default / BYOK best-effort
                                    // PATCH the server latch; AppStorage +
                                    // optimistic AppState clear the gate even
                                    // when the network call fails so the user
                                    // is never trapped on this screen.
                                    ChooseYourBrainScreen(
                                        viewModel: ChooseYourBrainViewModel(
                                            preferencesClient: appState.makeLLMPreferencesClient(),
                                            onboardingClient: appState.makeOnboardingClient(),
                                            onCompleted: {
                                                hasCompletedBrainChoice = true
                                                appState.markBrainConfiguredCompletedLocally()
                                                Task { await appState.loadOnboardingState() }
                                            }
                                        ),
                                        makeProvidersClient: { appState.makeProvidersClient() }
                                    )
                                } else if ShippedFeatures.bringYourOwnHermes && !hasSeenBYOHermesPrompt {
                                    // HER-219 — optional "point LuminaVault at
                                    // your own Hermes VPS" prompt. Final
                                    // onboarding step before the main shell.
                                    // Local-only gate; "Skip" or finishing the
                                    // setup sheet flips it so it never
                                    // re-presents.
                                    BYOHermesOnboardingGate(
                                        settingsClient: SettingsHTTPClient(
                                            client: appState.makeHTTPClient()
                                        ),
                                        httpClient: appState.makeHTTPClient(),
                                        onFinished: {
                                            hasSeenBYOHermesPrompt = true
                                        }
                                    )
                                } else {
                                    MainTabView()
                                        .environment(\.captureCoordinator, captureCoordinator)
                                }
                            } else {
                                CreateVaultView(
                                    vm: CreateVaultViewModel(
                                        vaultClient: VaultHTTPClient(client: appState.makeHTTPClient()),
                                        appState: appState
                                    )
                                )
                            }
                        } else if !hasSeenGetStarted {
                            GetStartedView {
                                withAnimation { hasSeenGetStarted = true }
                            }
                            .animation(nil, value: hasSeenGetStarted)
                        } else {
                            NavigationStack {
                                AuthLandingView(vm: makeAuthViewModel())
                            }
                            #if DEBUG
                            .overlay(alignment: .bottom) {
                                if !showSplash && !appState.isAuthenticated {
                                    EnvironmentTagView()
                                        .padding(.bottom, 8)
                                }
                            }
                            #endif
                        }
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.4), value: showSplash)
            .animation(.easeInOut(duration: 0.4), value: hasSeenGetStarted)
            .lvThemed(theme)
            .environment(appState)
            .environment(theme)
            .environment(notificationRouter)
            .environment(workspaceSelection)
            // HER-211 — universal 402 interceptor presents the paywall at
            // the root regardless of which tab/screen the failing call
            // originated from. AppState publishes `pendingPaywallID`
            // from the BaseHTTPClient `onPaymentRequired` callback.
            .sheet(
                item: Binding(
                    get: { appState.pendingPaywallID },
                    set: { appState.pendingPaywallID = $0 }
                )
            ) { presentation in
                PaywallView(paywallID: presentation.id, requiredTier: presentation.requiredTier)
                    .environment(appState)
                    .environment(theme)
            }
            .task {
                // HER-179 — bridge the AppDelegate to the SwiftUI-side
                // router so taps deep-link into the right surface.
                //
                // HER-214 — install the device-registration coordinator
                // as the APNS token observer. The UN-authorization prompt
                // itself fires from `SoulQuizContainerView` on save (see
                // the `onCompleted` closure on the gate above) so it lands
                // at the ticket-correct "after SOUL.md quiz" moment for
                // fresh sign-ups.
                appDelegate.router = notificationRouter
                appDelegate.onTokenAvailable = appState.deviceRegistration
                // Muse Stage D — a run's Live Activity left behind by a
                // process that was killed mid-run would otherwise claim
                // "still working" for hours.
                await AgentRunLiveActivity.endOrphans()
            }
            // HER-214 — warm-launch path only. If the system has already
            // granted notification permission on a previous run, APNS
            // hands us a token before any UI mounts; re-POST it so the
            // server row stays current. New sign-ups whose permission
            // status is still `.notDetermined` will see the prompt land
            // from the SOUL confirm step, not here.
            //
            // HER-100 — pull the onboarding ladder so the SOUL quiz gate
            // above renders the right surface on this sign-in.
            .task(id: appState.isAuthenticated) {
                guard appState.isAuthenticated else { return }
                if let hex = appDelegate.deviceTokenHex {
                    await appState.deviceRegistration.register(tokenHex: hex)
                }
                // Apple Reminders selective-sync — consent-gated start on auth
                // (cold launch + fresh login). Self-gates on the `reminders`
                // domain before touching EventKit.
                appState.startRemindersSync()
                await appState.loadOnboardingState()
                // HER-214 — covers the "returning user on a new device"
                // case where the SOUL quiz is bypassed (server already
                // reports `soulConfiguredCompleted == true`) but the
                // notification authorization status is still
                // `.notDetermined`. Fresh sign-ups still get the prompt
                // from the SoulQuizContainerView `onCompleted` closure
                // above; this hook only fires when the quiz is skipped.
                if appState.onboardingState?.soulConfiguredCompleted == true,
                   await NotificationsAppDelegate.shouldRequestAuthorization() {
                    await appDelegate.requestAuthorizationAndRegister()
                    if let hex = appDelegate.deviceTokenHex {
                        await appState.deviceRegistration.register(tokenHex: hex)
                    }
                }
            }
            .onOpenURL { url in
                // Muse Stage D — `luminavault://chat/<id>`: the proactive
                // push's `deepLink` and the Live Activity's `widgetURL`.
                // Routed like a notification tap; `MainTabView` opens it.
                // `luminavault://memory/<id>` is routed the same way and
                // `MainTabView` presents the memory as a sheet.
                switch NotificationRouter.deepLink(from: url) {
                case let .conversation(id):
                    notificationRouter.pendingDeepLink = .conversation(id: id)
                    return
                case let .memory(id):
                    notificationRouter.pendingDeepLink = .memory(id: id)
                    return
                case .learned:
                    // `luminavault://learned` — `MainTabView` presents the
                    // "What I learned this week" sheet.
                    notificationRouter.pendingDeepLink = .learned
                    return
                case .brief:
                    // `luminavault://brief` — the daily brief's chat link and
                    // push. `MainTabView` presents `BriefView`.
                    notificationRouter.pendingDeepLink = .brief
                    return
                case let .meeting(eventID):
                    // `luminavault://meeting/<id>` — the pre-meeting push.
                    // `MainTabView` presents `MeetingBriefSheet`.
                    notificationRouter.pendingDeepLink = .meeting(eventID: eventID)
                    return
                case let .brain(focus):
                    // `luminavault://brain[/<node id>]` — `MainTabView` opens
                    // the Brain tab, focused when an id is given.
                    notificationRouter.pendingDeepLink = .brain(focus: focus)
                    return
                default:
                    break
                }
                if handlePairingLink(url.absoluteString) { return }
                _ = GIDSignIn.sharedInstance.handle(url)
            }
            // Web sign-in QR. The payload is a universal link on the web app's
            // origin (`applinks:` in the entitlements), so pointing the iPhone
            // camera at the code opens the app here rather than reporting "No
            // usable data found" — a custom scheme is unopenable by Camera,
            // which is what the payload used to be.
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                guard let url = activity.webpageURL else { return }
                _ = handlePairingLink(url.absoluteString)
            }
            .sheet(item: $pendingPairing) { pairing in
                NavigationStack {
                    WebSignInApprovalView(
                        client: appState.makeHTTPClient(),
                        prefilled: (id: pairing.id, code: pairing.code)
                    )
                    .environment(appState)
                    .environment(theme)
                }
            }
            // HER-209: foreground transitions trigger a credential-state poll.
            // `.active` fires on cold launch AND every return-to-foreground.
            // HER-238: same hook refreshes the current user from /v1/auth/me
            // (debounced) so server-side profile changes flow into AppState.
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    Task { await checkAppleCredentialState() }
                    Task {
                        await appState.refreshCurrentUserIfNeeded(authClient: authClient)
                    }
                    Task {
                        await captureCoordinator?.drainShareExtensionQueue()
                    }
                    // Re-push the EventKit windows (reminders + calendar) so
                    // edits made in those apps while backgrounded reach the
                    // server cache the Hermes tools read.
                    if appState.isAuthenticated {
                        appState.syncRemindersOnForeground()
                        appState.syncCalendarOnForeground()
                    }
                } else if newPhase == .background {
                    // HER-39: arm the next BGTaskScheduler runs so the sync
                    // engine can drain its queue while the app is suspended.
                    BackgroundSyncRegistrar.scheduleNext()
                }
            }
            // HER-209: Apple emits this notification while the app is running
            // (e.g., user revokes from Settings without backgrounding).
            .task {
                for await _ in NotificationCenter.default.notifications(
                    named: ASAuthorizationAppleIDProvider.credentialRevokedNotification
                ) {
                    await appState.signOut()
                }
            }
            // BYO server: switching backend mode (or saving a new self-hosted
            // URL) changes which server `Config.apiBaseURL` resolves to. The
            // keychain holds a single session token tied to the *old* server,
            // so sign the user out and route them to the auth screen, which
            // now points at the newly-selected endpoint.
            .task {
                for await _ in NotificationCenter.default.notifications(
                    named: BackendModeStore.modeChangedNotification
                ) {
                    if appState.isAuthenticated {
                        await appState.signOut()
                    }
                }
            }
            // HER-34 — bring the capture coordinator up once the vault
            // is initialized. Stop it on sign-out so SwiftData / NWPath
            // resources don't leak across sessions.
            .task(id: appState.vaultInitialized) {
                if appState.vaultInitialized, captureCoordinator == nil {
                    let coord = CaptureCoordinator(
                        account: appState.captureAccount,
                        tokenProvider: { [appState] in appState.keychain.accessToken },
                        httpClient: appState.makeHTTPClient()
                    )
                    await coord.start()
                    captureCoordinator = coord
                } else if !appState.vaultInitialized, let coord = captureCoordinator {
                    await coord.stop()
                    captureCoordinator = nil
                }
            }
            .task {
                // HER-39 — once AppState is alive, hand the sync engine
                // to the BGTaskScheduler so a background task fired by the
                // system drains the queue. Idempotent reassignment is safe.
                BackgroundSyncRegistrar.drainHandler = { [appState] in
                    guard let tenantID = appState.currentUserId else { return }
                    await appState.syncManager.runUntilDrained(tenantID: tenantID)
                }
                // HER-39 — observe SyncManager state changes so the banner +
                // Settings row reflect live progress.
                appState.bootstrapSyncObservation()
            }
            .task {
                guard !biometricChecked else { return }
                biometricChecked = true
                await runBiometricUnlock()
                // Dismiss as soon as the unlock check resolves. There used to
                // be a flat 2s `Task.sleep` here; it gated on nothing and just
                // held a finished app behind the splash.
                withAnimation { showSplash = false }
            }
            #if DEBUG
            // `-BrainUITestScenario`: the Brain screen alone, on a stub.
            .brainUITestHarness()
            #endif
        }
    }

    private func runBiometricUnlock() async {
        guard appState.needsBiometricUnlock else { return }
        biometricUnlockFailed = false
        biometricAuthenticating = true
        let ok = await BiometricsService.shared.authenticate(reason: "Unlock LuminaVault")
        biometricAuthenticating = false
        if ok {
            appState.unlockStoredSession()
        } else {
            biometricUnlockFailed = true
        }
    }

    private func clearStoredSessionForSignIn() async {
        await appState.signOut()
        biometricUnlockFailed = false
        biometricAuthenticating = false
        hasSeenGetStarted = true
    }

    // HER-209 acceptance: "Revocation in iOS Settings logs the user out within
    // 5 s of next app foreground." `credentialState(forUserID:)` returns
    // sub-second on warm devices.
    /// Present the approval sheet for a scanned web sign-in link.
    ///
    /// Returns whether the URL was one of ours, so `onOpenURL` can fall through
    /// to Google's handler for everything else.
    ///
    /// Approving mints tokens for the *signed-in* account, so a link opened
    /// while signed out has nothing to approve with — the sheet would only be
    /// able to fail a 401. Dropping it silently is the honest outcome: the web
    /// page the code came from stays on its "waiting" state, which is the same
    /// thing the user sees if they never scan at all.
    @MainActor
    private func handlePairingLink(_ raw: String) -> Bool {
        guard let parsed = WebSignInApprovalViewModel.parse(raw) else { return false }
        guard appState.isAuthenticated else { return true }
        appState.sheetRequestToken += 1
        pendingPairing = PendingPairingApproval(id: parsed.id, code: parsed.code)
        return true
    }

    private func checkAppleCredentialState() async {
        guard let userID = appState.keychain.appleUserId else { return }
        do {
            let state = try await ASAuthorizationAppleIDProvider()
                .credentialState(forUserID: userID)
            // `.notFound` mirrors `.revoked` for our purposes: the local Apple
            // ID can no longer satisfy our session, so we tear it down.
            if state == .revoked || state == .notFound {
                await appState.signOut()
            }
        } catch {
            // Transient errors (e.g., no network at cold start) shouldn't sign
            // the user out — we'll re-check on the next foreground.
        }
    }
}
