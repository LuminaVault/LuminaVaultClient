import Foundation

enum SetupPreset: String, CaseIterable, Identifiable {
    case claude
    case codex
    case hermes
    case anything

    var id: String { rawValue }

    var label: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .hermes: "Hermes"
        case .anything: "Anything"
        }
    }
}

enum SetupPrompts {
    static let preamble =
        "Set this up for me on this LuminaVault account. Hermes is the backend. Confirm when it is ready."

    static func prompt(for preset: SetupPreset, custom: String = "") -> String {
        switch preset {
        case .claude:
            return """
            \(preamble)

            Connect Claude Code so I can use it from this vault.
            1. Check whether the Claude Code CLI or skill is already available.
            2. If not, install or add the official skill the way Hermes expects.
            3. Authenticate if needed and verify a simple ping works.
            4. Tell me what I can ask you to do next.
            """
        case .codex:
            return """
            \(preamble)

            Connect Codex / the OpenAI coding agent so I can use it from this vault.
            1. Check whether Codex CLI or the matching skill is already available.
            2. If not, install or add it the way Hermes expects.
            3. Authenticate if needed and verify a simple ping works.
            4. Tell me what I can ask you to do next.
            """
        case .hermes:
            return """
            \(preamble)

            Connect or verify Hermes for this account.
            1. Check whether a Hermes gateway is already configured and reachable.
            2. If not, walk me through managed vs bring-your-own and apply the config.
            3. Confirm chat, skills, cron, and tools are visible.
            4. Tell me what I can ask you to do next.
            """
        case .anything:
            let request = custom.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = request.isEmpty ? "the integration I describe next" : request
            return """
            \(preamble)

            \(body)

            1. Figure out what needs to be installed, configured, or authenticated.
            2. Do the setup you can do yourself, and ask me only for secrets or logins you cannot complete.
            3. Verify it works, then tell me how to use it.
            """
        }
    }

    /// What to send Muse (or any assistant that builds its own connectors) so it
    /// connects to the vault's MCP server. Mirrors `museMessage` in the web
    /// app's `src/lib/settings/mcp-setup.ts` word for word. It never holds a key:
    /// the key goes only into the assistant's own secure credential prompt.
    static func museMessage(url: String) -> String {
        [
            "Create a custom connector named LuminaVault. It is a remote MCP server using streamable HTTP at \(url).",
            "It needs the header \"Authorization: Bearer <key>\".",
            "Ask me for the key through your secure credential prompt, not in this chat.",
            "Then list its tools to check that it works.",
        ].joined(separator: " ")
    }

    /// Questions a brand-new key can already answer, for the "What can it do?"
    /// list in Agent connections. Each one is served by a read-only tool in the
    /// server's catalog (LuminaVaultServerV2 `internal/modules/mcp/catalog.go`),
    /// named beside it; none needs Allow changes or the personal-data grant.
    /// Mirrors `ASSISTANT_EXAMPLES` in the web app's `mcp-setup.ts`.
    static let assistantExamples: [String] = [
        "What did I write about the launch plan?", // tool: search
        "Which notes did I change this week?", // tool: recent
        "What have I decided lately?", // tool: memory_context
    ]

    /// The public guide on the web app (its `/connect` page), for "Learn more".
    /// app.luminavault.fyi is the web app's production origin (PUBLIC_SITE_URL).
    /// `from=app` marks a visit from the app, like every app guide link: a guide
    /// page shows no pricing link when opened that way (App Store 3.1.1).
    static let connectGuideURL = URL(string: "https://app.luminavault.fyi/connect?from=app")!
}
