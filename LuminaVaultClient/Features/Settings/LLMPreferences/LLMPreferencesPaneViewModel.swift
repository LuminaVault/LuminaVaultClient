// LuminaVaultClient/LuminaVaultClient/Features/Settings/LLMPreferences/LLMPreferencesPaneViewModel.swift
//
// HER-252 — primary model + fallback chain editor. Local state mirrors
// the server snapshot until the user taps Save, at which point we PUT
// the whole thing and replace local state with the server's view.
//
// HER-300 ticket 5 — extends the editor with a `mode` field
// (`.managed` vs `.byok`). The view binds a segmented picker to this
// flag; the BYOK editor is rendered disabled when `mode == .managed`
// so users can preview-without-editing.
//
// Managed requests intentionally omit provider/model policy. The backend
// selects the funded route and returns the effective provider/model for this
// view to render.

import Foundation
import LuminaVaultShared
import SwiftUI

@Observable
@MainActor
final class LLMPreferencesPaneViewModel {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    var state: LoadState = .loading
    /// HER-300 — `.managed` keeps the user on the LuminaVault-funded
    /// default; `.byok` routes traffic through the user's API keys.
    var mode: LLMBrainMode = .managed
    var primaryProvider: ProviderID = .anthropic
    var primaryModel: String = ""
    /// Editable rows, not wire types. Each carries a stable id so the editor's
    /// `ForEach` survives reorder and delete — see `FallbackRouteUIModel`.
    var fallbackChain: [FallbackRouteUIModel] = []
    /// Provider routing constraints (BYOK only). Empty allowed = all allowed.
    /// A provider is never in both sets.
    var allowedProviders: Set<ProviderID> = []
    var blockedProviders: Set<ProviderID> = []
    /// BYOK v2 — inline API key entry for the selected primary provider, so
    /// provider + model + key live on one screen. Saved (PUT credential)
    /// alongside the preference on Save; cleared after a successful write so
    /// the field never displays a stored secret.
    var apiKeyInput: String = ""
    /// Tracks whether local state has diverged from the last server
    /// snapshot. Save button uses it to enable/disable.
    var hasUnsavedChanges: Bool = false

    /// Live model lists fetched per provider from
    /// `GET /v1/me/providers/{id}/models`. Takes precedence over the offline
    /// catalog so rotating lists (e.g. Nous free models) stay current.
    var liveModels: [ProviderID: [LLMModelInfo]] = [:]
    /// True while a live model fetch for the current provider is in flight.
    var modelsLoading: Bool = false
    var routerProfiles: [RouterProfileDTO] = []
    var selectedRouterProfileID: UUID?
    var routerDashboard: RouterDashboardResponse?
    /// Whether an OpenRouter key or base URL is stored. Nil when the
    /// providers list could not load: unknown, so nothing is hidden or changed.
    var openRouterCredential: Bool?
    var qualityWeight = 50.0
    var costWeight = 25.0
    var softBudgetUSD = 0.0
    var hardBudgetUSD = 0.0
    var routerDirty = false
    /// Task-aware routing policy (Auto / presets / locked). Stored on router profile.
    var routingPolicy: LLMRoutingPolicy = .autoSmart

    private let client: LLMPreferencesClientProtocol
    private let providersClient: ProvidersClientProtocol
    private let routerClient: RouterClientProtocol?
    private var lastServerSnapshot: LLMPreferencesGetResponse?

    init(
        client: LLMPreferencesClientProtocol,
        providersClient: ProvidersClientProtocol,
        routerClient: RouterClientProtocol? = nil
    ) {
        self.client = client
        self.providersClient = providersClient
        self.routerClient = routerClient
    }

    /// Model list for the selected provider: the live fetch when available,
    /// else the curated offline catalog. Empty → the provider (e.g. ollama)
    /// uses a free-text model field instead of a picker.
    var availableModels: [LLMModelInfo] {
        liveModels[primaryProvider] ?? LLMModelCatalog.models(for: primaryProvider)
    }

    /// Fetch the live model list for a provider and merge it over the
    /// catalog. Failures are swallowed — the offline catalog already backs
    /// `availableModels`, so a dead fetch must not break the picker.
    func refreshModels(for provider: ProviderID) async {
        modelsLoading = true
        defer {
            if provider == primaryProvider {
                modelsLoading = false
            }
        }
        guard let response = try? await providersClient.models(provider),
              !response.models.isEmpty
        else { return }
        liveModels[provider] = response.models
        // If the freshly-loaded list doesn't contain the current model and
        // this is still the active provider, seed a valid default.
        if mode == .byok, provider == primaryProvider,
           !response.models.contains(where: { $0.id == primaryModel })
        {
            primaryModel = response.models.first?.id ?? primaryModel
        }
    }

    var usesModelCatalog: Bool {
        !availableModels.isEmpty
    }

    /// Picker rows: the curated catalog plus the currently-selected model when
    /// it isn't in the catalog (e.g. a previously-saved managed default like
    /// `qwen/...`, or a custom id). Guarantees the Picker selection always has
    /// a matching tag — otherwise SwiftUI warns + behaves undefined.
    var modelPickerOptions: [LLMModelInfo] {
        var options = availableModels
        if !primaryModel.isEmpty, !options.contains(where: { $0.id == primaryModel }) {
            options.insert(LLMModelInfo(id: primaryModel, displayName: primaryModel), at: 0)
        }
        return options
    }

    /// The value the Model `Picker` should bind its `selection` to. SwiftUI
    /// emits "selection is invalid and does not have an associated tag" when
    /// the bound value isn't among the rendered `.tag`s — which happens on the
    /// pre-load empty default and during the multi-property `apply()` update,
    /// where `selection` can be read a frame before `modelPickerOptions`
    /// recomputes. Coercing the getter to an always-present option silences the
    /// warning and keeps the picker deterministic; the real value is still
    /// written through the setter.
    var pickerSelectedModel: String {
        let options = modelPickerOptions
        if options.contains(where: { $0.id == primaryModel }) {
            return primaryModel
        }
        return options.first?.id ?? ""
    }

    /// Auto (Smart) is OpenRouter-only: Managed mode (the system key lives
    /// server-side) or BYOK with a stored OpenRouter key or base URL, whatever
    /// the primary provider. The server enforces the same rule
    /// (`AUTO_REQUIRES_OPENROUTER`). An OpenRouter key typed here counts:
    /// Save stores it before the router write.
    var isAutoRoutingAvailable: Bool {
        if mode == .managed || openRouterCredential != false {
            return true
        }
        return primaryProvider == .openRouter
            && !apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Drops `autoSmart` when the current mode/provider can no longer route
    /// Auto, so a save never trips the server's gate.
    private func enforceAutoRoutingEligibility() {
        guard routingPolicy == .autoSmart, !isAutoRoutingAvailable else { return }
        selectRoutingPolicy(.balanced)
    }

    /// HER-300 — mode switch. Entering BYOK clears any managed placeholder
    /// model (the server sends a generic brain label under managed) and
    /// seeds the provider's catalog default instead.
    func selectMode(_ newMode: LLMBrainMode) {
        mode = newMode
        if newMode == .byok {
            let models = LLMModelCatalog.models(for: primaryProvider)
            if !models.isEmpty, !models.contains(where: { $0.id == primaryModel }) {
                primaryModel = models.first?.id ?? ""
            }
        }
        enforceAutoRoutingEligibility()
        markDirty()
    }

    /// Switch primary provider and seed a sensible default model from the
    /// catalog so the picker is never left on a model the provider can't serve.
    func selectProvider(_ provider: ProviderID) {
        primaryProvider = provider
        let models = LLMModelCatalog.models(for: provider)
        if let first = models.first, !models.contains(where: { $0.id == primaryModel }) {
            primaryModel = first.id
        }
        apiKeyInput = ""
        enforceAutoRoutingEligibility()
        markDirty()
        let target = provider
        Task { await refreshModels(for: target) }
    }

    func load() async {
        state = .loading
        do {
            let response = try await client.get()
            apply(response)
            state = .loaded
            // Before the router: the profile's policy is checked against it.
            let credentials = try? await providersClient.list()
            openRouterCredential = credentials.map { list in
                list.providers.contains { $0.provider == .openRouter && $0.hasCredential }
            }
            await loadRouter()
            await refreshModels(for: primaryProvider)
        } catch {
            state = .failed(Self.message(for: error))
        }
    }

    /// A typed OpenRouter key makes Auto available, so clearing it must take
    /// Auto away again before Save sends it.
    func updateAPIKeyInput(_ value: String) {
        apiKeyInput = value
        enforceAutoRoutingEligibility()
        markDirty()
    }

    func save() async {
        // Last check: the preferences PUT lands before the router write, so a
        // refused Auto would leave the save half-applied.
        enforceAutoRoutingEligibility()
        var storedOpenRouterKey = false
        do {
            let body: LLMPreferencesPutRequest
            switch mode {
            case .managed:
                // The backend owns the funded provider/model policy and
                // returns the effective route in its response. These inert
                // values only satisfy the current v1 wire schema.
                body = LLMPreferencesPutRequest(
                    mode: .managed,
                    primaryProvider: .custom,
                    primaryModel: "",
                    fallbackChain: []
                )
            case .byok:
                // BYOK v2 — persist the inline API key for the selected
                // provider first (if entered) so the credential exists before
                // the preference points routing at it. ollama uses a host URL
                // (baseUrl), every other provider an apiKey.
                let trimmedKey = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedKey.isEmpty {
                    let kind = ProvidersPaneViewModel.defaultKind(for: primaryProvider)
                    let credential = ProviderCredentialPutRequest(
                        kind: kind,
                        apiKey: kind == .hostURL ? nil : trimmedKey,
                        baseUrl: kind == .hostURL ? trimmedKey : nil,
                        label: nil
                    )
                    _ = try await providersClient.upsert(primaryProvider, credential)
                    if primaryProvider == .openRouter {
                        openRouterCredential = true
                        storedOpenRouterKey = true
                    }
                }
                body = LLMPreferencesPutRequest(
                    mode: .byok,
                    primaryProvider: primaryProvider,
                    primaryModel: primaryModel,
                    fallbackChain: fallbackRoutes,
                    allowedProviders: Array(allowedProviders),
                    blockedProviders: Array(blockedProviders)
                )
            }
            let response = try await client.put(body)
            if routerDirty, let routerClient, let selected = selectedRouterProfile {
                // The preferences PUT above moves the default profile on: it
                // bumps the revision and, on a switch to BYOK, replaces the
                // routes. Build the write from the profile as it is now, not as
                // it was read — the old revision answers 409, and the old
                // routes may be the managed placeholder the pane was shown.
                let profile = try await routerClient.profiles().profiles
                    .first { $0.id == selected.id } ?? selected
                let latency = max(0, 100 - Int(qualityWeight.rounded()) - Int(costWeight.rounded()))
                let request = RouterProfileWriteRequest(
                    name: profile.name,
                    mode: mode,
                    objective: RouterObjectiveWeightsDTO(
                        quality: Int(qualityWeight.rounded()),
                        cost: Int(costWeight.rounded()),
                        latency: latency
                    ),
                    budget: RouterBudgetPolicyDTO(
                        softLimitUsdMicros: softBudgetUSD > 0 ? Int64(softBudgetUSD * 1_000_000) : nil,
                        hardLimitUsdMicros: hardBudgetUSD > 0 ? Int64(hardBudgetUSD * 1_000_000) : nil
                    ),
                    allowedProviders: Array(allowedProviders),
                    blockedProviders: Array(blockedProviders),
                    defaultAction: profile.defaultAction,
                    rules: profile.rules,
                    routingPolicy: routingPolicy,
                    expectedRevision: profile.revision
                )
                let updated = try await routerClient.updateProfile(id: profile.id, request: request)
                if let index = routerProfiles.firstIndex(where: { $0.id == updated.id }) {
                    routerProfiles[index] = updated
                }
                _ = try await routerClient.bind(scope: .user, scopeID: "me", profileID: profile.id)
                routerDirty = false
            }
            apiKeyInput = ""
            apply(response)
            // A profile shown as Balanced only for want of this key shows its
            // own policy again.
            if storedOpenRouterKey, !routerDirty {
                applyRouterProfile()
            }
        } catch {
            state = .failed(Self.message(for: error))
        }
    }

    /// The chain as the wire sees it: order is the array's order.
    var fallbackRoutes: [ModelRouteDTO] {
        fallbackChain.map(\.route)
    }

    func addFallback() {
        fallbackChain.append(FallbackRouteUIModel(provider: .anthropic, model: ""))
        markDirty()
    }

    /// `offsets` come from `.onDelete`, which indexes the *rendered* order —
    /// and the rendered order is `fallbackChain` itself.
    func removeFallback(at offsets: IndexSet) {
        fallbackChain.remove(atOffsets: offsets)
        markDirty()
    }

    func moveFallback(from source: IndexSet, to destination: Int) {
        fallbackChain.move(fromOffsets: source, toOffset: destination)
        markDirty()
    }

    /// Edits a step **by identity**, never by index. A row's position changes
    /// under a reorder or a delete while the view that owns the pending edit
    /// does not, so an index-keyed write lands on whichever route slid into
    /// that slot. Unknown ids are ignored — the row was deleted mid-edit.
    func updateFallback(id: UUID, provider: ProviderID? = nil, model: String? = nil) {
        guard let index = fallbackChain.firstIndex(where: { $0.id == id }) else { return }
        if let provider { fallbackChain[index].provider = provider }
        if let model { fallbackChain[index].model = model }
        markDirty()
    }

    func markDirty() {
        // A pending inline API key is itself an unsaved change.
        if !apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            hasUnsavedChanges = true
            return
        }
        guard let snapshot = lastServerSnapshot else {
            hasUnsavedChanges = true
            return
        }
        hasUnsavedChanges = !(
            snapshot.mode == mode &&
                snapshot.primaryProvider == primaryProvider &&
                // Under managed the model is the server's, not an edit: the
                // snapshot holds the brain label and `apply` clears it locally.
                (mode == .managed || snapshot.primaryModel == primaryModel) &&
                snapshot.fallbackChain == fallbackRoutes &&
                Set(snapshot.allowedProviders) == allowedProviders &&
                Set(snapshot.blockedProviders) == blockedProviders
        )
    }

    /// Toggles a provider's allow-list membership (mutually exclusive with
    /// the block-list).
    func toggleAllowed(_ provider: ProviderID) {
        if allowedProviders.contains(provider) {
            allowedProviders.remove(provider)
        } else {
            allowedProviders.insert(provider)
            blockedProviders.remove(provider)
        }
        markDirty()
    }

    /// Toggles a provider's block-list membership (mutually exclusive with
    /// the allow-list).
    func toggleBlocked(_ provider: ProviderID) {
        if blockedProviders.contains(provider) {
            blockedProviders.remove(provider)
        } else {
            blockedProviders.insert(provider)
            allowedProviders.remove(provider)
        }
        markDirty()
    }

    /// HER-300 — `canSave` enables the Save button. Managed mode is
    /// always saveable when dirty (the backend selects the route); BYOK
    /// additionally requires a
    /// non-empty primary model slug.
    var canSave: Bool {
        guard hasUnsavedChanges || routerDirty else { return false }
        switch mode {
        case .managed:
            return true
        case .byok:
            return !primaryModel.isEmpty
        }
    }

    private func apply(_ response: LLMPreferencesGetResponse) {
        mode = response.mode
        primaryProvider = response.primaryProvider
        // Under managed the server sends the brain label here, not a model id.
        // Held as the model, a switch to BYOK would send it back as one.
        primaryModel = response.mode == .managed ? "" : response.primaryModel
        // A server snapshot replaces the chain wholesale, so rows are new
        // rows and get new ids. Identity only has to survive the edits the
        // user makes between two loads.
        fallbackChain = FallbackRouteUIModel.rows(from: response.fallbackChain)
        allowedProviders = Set(response.allowedProviders)
        blockedProviders = Set(response.blockedProviders)
        // Catalog-backed providers should never sit on an empty model (the
        // Picker has no "" tag). Seed the first catalog entry; free-text
        // providers (e.g. ollama) keep whatever the server sent.
        if usesModelCatalog, primaryModel.isEmpty {
            primaryModel = availableModels.first?.id ?? ""
        }
        lastServerSnapshot = response
        hasUnsavedChanges = false
    }

    var selectedRouterProfile: RouterProfileDTO? {
        guard let selectedRouterProfileID else { return nil }
        return routerProfiles.first { $0.id == selectedRouterProfileID }
    }

    /// Whether the stored profile carries a limit. Read from the profile, not
    /// the edited fields: clearing a field must not remove it before Save.
    var hasSavedBudget: Bool {
        guard let budget = selectedRouterProfile?.budget else { return false }
        return (budget.softLimitUsdMicros ?? 0) > 0 || (budget.hardLimitUsdMicros ?? 0) > 0
    }

    var latencyWeight: Int {
        max(0, 100 - Int(qualityWeight.rounded()) - Int(costWeight.rounded()))
    }

    func selectRouterProfile(_ id: UUID) {
        selectedRouterProfileID = id
        applyRouterProfile()
        routerDirty = true
    }

    func updateQualityWeight(_ value: Double) {
        qualityWeight = min(100, max(0, value))
        costWeight = min(costWeight, 100 - qualityWeight)
        routerDirty = true
    }

    func updateCostWeight(_ value: Double) {
        costWeight = min(100 - qualityWeight, max(0, value))
        routerDirty = true
    }

    private func loadRouter() async {
        guard let routerClient else { return }
        do {
            let profileResponse = try await routerClient.profiles()
            routerProfiles = profileResponse.profiles
            selectedRouterProfileID = profileResponse.defaultProfileID
            applyRouterProfile()
        } catch {
            // Legacy Intelligence settings remain usable against older servers.
            // Drop what an earlier load showed: Save must not write a profile
            // this load could not read.
            routerProfiles = []
            selectedRouterProfileID = nil
            routerDirty = false
        }
        // Only the month's numbers: the profiles must load without them.
        routerDashboard = try? await routerClient.dashboard()
    }

    private func applyRouterProfile() {
        guard let profile = selectedRouterProfile else { return }
        qualityWeight = Double(profile.objective.quality)
        costWeight = Double(profile.objective.cost)
        softBudgetUSD = Double(profile.budget.softLimitUsdMicros ?? 0) / 1_000_000
        hardBudgetUSD = Double(profile.budget.hardLimitUsdMicros ?? 0) / 1_000_000
        routingPolicy = profile.routingPolicy
        // Apply preset objective weights when selecting a named preset.
        // A profile on Auto (Smart) the server would refuse to save: BYOK with
        // no OpenRouter credential. Show what Save will write. Not marked
        // dirty, so opening the pane never asks to save; the next router save
        // stores it.
        if routingPolicy == .autoSmart, !isAutoRoutingAvailable {
            routingPolicy = .balanced
        }
        if let preset = routingPolicy.presetObjective {
            qualityWeight = Double(preset.quality)
            costWeight = Double(preset.cost)
        }
        routerDirty = false
    }

    func selectRoutingPolicy(_ policy: LLMRoutingPolicy) {
        routingPolicy = policy
        if let preset = policy.presetObjective {
            qualityWeight = Double(preset.quality)
            costWeight = Double(preset.cost)
        }
        routerDirty = true
        hasUnsavedChanges = true
    }

    private static func message(for error: Error) -> String {
        if let apiError = error as? APIError {
            switch apiError {
            case .unauthorized: return "Session expired — sign in again."
            case .networkFailure: return "Network unavailable."
            case let .httpError(_, data):
                if String(decoding: data, as: UTF8.self)
                    .contains(LLMRoutingErrorCode.autoRequiresOpenRouter)
                {
                    return "Auto (Smart) needs an OpenRouter key. Add one or switch to Managed."
                }
                return "Couldn't load preferences."
            default: return "Couldn't load preferences."
            }
        }
        return "Couldn't load preferences."
    }
}
