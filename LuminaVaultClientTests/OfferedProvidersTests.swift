// LuminaVaultClientTests/OfferedProvidersTests.swift
//
// What Settings offers when production runs no Hermes and three providers are
// supported, without losing anything a user set up before.

import Foundation
import LuminaVaultShared
import Testing
@testable import LuminaVaultClient

@MainActor
struct OfferedProvidersTests {
    @Test func `offers the supported providers only`() {
        #expect(ProviderID.choices() == [.anthropic, .openai, .gemini])
        #expect(ProviderID.choices(keeping: [.openai]) == [.anthropic, .openai, .gemini])
    }

    /// Without its tag the picker would have an invalid selection.
    @Test func `keeps a provider the user already saved`() {
        #expect(ProviderID.choices(keeping: [.openRouter]) == [.anthropic, .openai, .gemini, .openRouter])
    }

    @Test func `drops connections nobody can set up`() {
        let shown = ConnectionsHubViewModel.visible([
            Self.row("server:api", .server, .connected),
            Self.row("hermes:managed", .hermesServer, .connected),
            Self.row("gateway:telegram", .hermesGateway, .needsSetup),
            Self.row("nous:portal", .nous, .needsSetup),
            Self.row("linked:xai", .linkedAccount, .needsSetup),
            Self.row("provider:nvidia", .llmProvider, .needsSetup, .nvidia),
            Self.row("provider:gemini", .llmProvider, .needsSetup, .gemini),
            Self.row("calendar:google", .calendar, .needsSetup),
        ])
        #expect(shown.map(\.id) == ["server:api", "provider:gemini", "calendar:google"])
    }

    @Test func `keeps connections the user set up`() {
        let shown = ConnectionsHubViewModel.visible([
            Self.row("provider:xai", .llmProvider, .error, .xai),
            Self.row("nous:portal", .nous, .connected),
        ])
        #expect(shown.map(\.id) == ["provider:xai", "nous:portal"])
    }

    @Test func `drops events about connections the app does not offer`() {
        let kinds: [ConnectionKind] = [.server, .hermesServer, .hermesGateway, .calendar, .llmProvider]
        let events = kinds.map {
            ConnectionDiagnosticEventDTO(id: UUID(), occurredAt: .now, kind: $0, severity: .info, message: "")
        }
        #expect(ConnectionsHubViewModel.visible(events).map(\.kind) == [.server, .calendar, .llmProvider])
    }

    @Test func `leaves out the embeddings key plugin only`() {
        #expect(!PluginStoreViewModel.isListed("byok-embeddings", installs: [:]))
        #expect(PluginStoreViewModel.isListed("readwise", installs: [:]))
    }

    private static func row(
        _ id: String, _ kind: ConnectionKind, _ health: ConnectionHealth, _ provider: ProviderID? = nil,
    ) -> ConnectionSummaryDTO {
        ConnectionSummaryDTO(id: id, kind: kind, title: id, health: health, providerID: provider)
    }
}
