// LuminaVaultClient/LuminaVaultClient/Features/Settings/Connections/ConnectionsHubViewModel.swift
import Foundation

@Observable
@MainActor
final class ConnectionsHubViewModel {
    var connections: [ConnectionSummaryDTO] = []
    var events: [ConnectionDiagnosticEventDTO] = []
    var isLoading = false
    var isTesting = false
    var errorMessage: String?
    var checkedAt: Date?

    private let client: any ConnectionsClientProtocol

    init(client: any ConnectionsClientProtocol) {
        self.client = client
    }

    func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let summary = try await client.summary()
            connections = Self.visible(summary.connections)
            checkedAt = summary.checkedAt
            events = try await Self.visible(client.events(limit: 20).events)
        } catch {
            errorMessage = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// The connections worth listing. The server reports every one it knows,
    /// including a managed Hermes it always calls connected and the gateways
    /// and providers this app does not offer. Something the user did set up stays.
    static func visible(_ connections: [ConnectionSummaryDTO]) -> [ConnectionSummaryDTO] {
        connections.filter { connection in
            let unset = connection.health == .needsSetup
            switch connection.kind {
            case .hermesServer: return ShippedFeatures.bringYourOwnHermes
            case .hermesGateway: return ShippedFeatures.messagingGateways
            case .llmProvider:
                guard let provider = connection.providerID else { return true }
                return !unset || ProviderID.offered.contains(provider)
            case .nous, .linkedAccount: return ShippedFeatures.subscriptionLinking || !unset
            case .calendar, .plugin, .server: return true
            }
        }
    }

    /// Leaves out events about the kinds of connection this app does not offer.
    static func visible(_ events: [ConnectionDiagnosticEventDTO]) -> [ConnectionDiagnosticEventDTO] {
        events.filter { event in
            switch event.kind {
            case .hermesServer: ShippedFeatures.bringYourOwnHermes
            case .hermesGateway: ShippedFeatures.messagingGateways
            case .llmProvider, .nous, .linkedAccount, .calendar, .plugin, .server: true
            }
        }
    }

    func testAll() async {
        isTesting = true
        errorMessage = nil
        defer { isTesting = false }

        do {
            _ = try await client.testAll()
            await load()
        } catch {
            errorMessage = (error as? APIError)?.errorDescription ?? error.localizedDescription
        }
    }
}
