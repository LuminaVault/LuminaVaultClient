import Foundation
@testable import LuminaVaultClient
import Testing

@Suite("Setup with Lumina prompts")
struct SetupPromptsTests {
    @Test func claudePromptMentionsHermesAndClaude() {
        let prompt = SetupPrompts.prompt(for: .claude)
        #expect(prompt.contains("Claude Code"))
        #expect(prompt.contains("Hermes is the backend"))
    }

    @Test func anythingPromptIncludesCustomRequest() {
        let prompt = SetupPrompts.prompt(for: .anything, custom: "Install Higgsfield")
        #expect(prompt.contains("Install Higgsfield"))
    }

    @Test func museMessageCarriesTheAddressAndWhereTheKeyGoesButNoKey() {
        let url = "https://api.example.test/v1/mcp"
        let message = SetupPrompts.museMessage(url: url)
        #expect(message == "Create a custom connector named LuminaVault. It is a remote MCP server using streamable HTTP at https://api.example.test/v1/mcp. It needs the header \"Authorization: Bearer <key>\". Ask me for the key through your secure credential prompt, not in this chat. Then list its tools to check that it works.")
        #expect(message.contains("at \(url)."))
        #expect(message.contains("LuminaVault"))
        #expect(message.contains("secure credential prompt"))
        #expect(!message.contains("lv_"))
    }

    @Test func assistantExamplesAreAFewQuestions() {
        #expect((2...3).contains(SetupPrompts.assistantExamples.count))
        #expect(SetupPrompts.assistantExamples.allSatisfy { $0.hasSuffix("?") })
    }

    @Test func learnMoreOpensThePublicConnectGuide() {
        #expect(SetupPrompts.connectGuideURL.absoluteString == "https://app.luminavault.fyi/connect?from=app")
    }
}
