import SwiftUI
import UIKit

struct AgentConnectionsView: View {
    @State private var viewModel: AgentConnectionsViewModel
    @State private var copied = false
    @State private var assistantMessageCopied = false

    init(client: any AgentConnectionsClientProtocol) {
        _viewModel = State(initialValue: AgentConnectionsViewModel(client: client))
    }

    var body: some View {
        List {
            Section {
                Text("Create a key, then paste the snippet into Claude Code, Codex, Hermes, or any MCP client. A new key can only search and read until you allow changes. The key is shown once.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let issued = viewModel.issued {
                issuedSection(issued)
            }

            whatCanItDoSection

            if let preview = viewModel.preview {
                assistantSection(url: preview.url)
            }

            Section {
                TextField("Name (laptop, work desktop)", text: $viewModel.nameInput)
                Picker("Client", selection: $viewModel.selectedKind) {
                    ForEach(AgentClientKind.allCases, id: \.self) { kind in
                        Text(kind.label).tag(kind)
                    }
                }
                .onChange(of: viewModel.selectedKind) { _, kind in
                    Task { await viewModel.selectKind(kind) }
                }
                Toggle("Health, Calendar & Reminders", isOn: $viewModel.allowPersonalData)
                Toggle("Allow changes", isOn: $viewModel.allowWrites)
                Button("Create connection") {
                    Task { await viewModel.create() }
                }
                .disabled(viewModel.isWorking)
            } header: {
                Text("New connection")
            } footer: {
                Text("Name it after the machine the key will live on. Health, Calendar & Reminders lets the agent read the Apple data you allowed. Allow changes lets it save memories, rebuild your search index, and add calendar events or reminders. If you lose the key, revoke it and make another.")
            }

            if let preview = viewModel.preview, viewModel.issued == nil {
                Section {
                    Text(preview.config)
                        .font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled)
                } header: {
                    Text("Setup preview — \(preview.configLabel)")
                } footer: {
                    Text("This uses a placeholder key. Create a connection to get a real one.")
                }
            }

            Section {
                if viewModel.isLoading && viewModel.connections.isEmpty {
                    ProgressView()
                } else if viewModel.connections.isEmpty {
                    Text("No agent connections yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.connections) { connection in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(connection.name)
                                .font(.body.weight(.semibold))
                            Text("\(connection.clientKind.label) · \(connection.tokenPrefix)…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(connection.lastUsedAt == nil ? "Never used" : "Last used \(connection.lastUsedAt!.formatted(.relative(presentation: .named)))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Toggle("Health, Calendar & Reminders", isOn: personalDataBinding(connection))
                                .font(.caption)
                            Toggle("Allow changes", isOn: accessBinding(connection))
                                .font(.caption)
                        }
                        .disabled(viewModel.isWorking)
                        .swipeActions {
                            Button("Revoke", role: .destructive) {
                                Task { await viewModel.revoke(connection) }
                            }
                        }
                    }
                }
            } header: {
                Text("Active keys")
            }

            if let error = viewModel.errorMessage {
                Section {
                    Text(error).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Connect your AI assistant")
        .navigationBarTitleDisplayMode(.inline)
        .task { await viewModel.load() }
    }

    private func personalDataBinding(_ connection: AgentConnectionDTO) -> Binding<Bool> {
        Binding(
            get: { connection.allowPersonalData },
            set: { allowed in Task { await viewModel.setPersonalData(connection, allowed: allowed) } }
        )
    }

    private func accessBinding(_ connection: AgentConnectionDTO) -> Binding<Bool> {
        Binding(
            get: { connection.access == .readWrite },
            set: { allowed in Task { await viewModel.setAccess(connection, allowed ? .readWrite : .read) } }
        )
    }

    /// Why connect at all: questions a new, read-only key can already answer,
    /// and the public guide. No third-party names (App Store copy).
    private var whatCanItDoSection: some View {
        Section {
            ForEach(SetupPrompts.assistantExamples, id: \.self) { example in
                Text("\u{201C}\(example)\u{201D}")
            }
            Link(destination: SetupPrompts.connectGuideURL) {
                Label("Learn more", systemImage: "arrow.up.right.square")
            }
        } header: {
            Text("What can it do?")
        } footer: {
            Text("Ask your AI assistant about your vault in plain words. It looks the answer up in your notes.")
        }
    }

    /// For assistants that build the connection themselves when asked. The
    /// message and the share sheet carry the address only, never a key.
    @ViewBuilder
    private func assistantSection(url: String) -> some View {
        let message = SetupPrompts.museMessage(url: url)
        Section {
            Text("Some assistants build the connection themselves when you ask. They need a key.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                Text("1. Muse: create a key named Muse below and copy it.")
                Button("Fill in the form") {
                    Task { await viewModel.prepare(name: "Muse") }
                }
                .disabled(viewModel.isWorking)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("2. Send this message to your assistant.")
                Text(message)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
            }
            Button(assistantMessageCopied ? "Copied" : "Copy message") {
                UIPasteboard.general.string = message
                assistantMessageCopied = true
            }
            ShareLink(item: message) {
                Label("Send setup to my computer", systemImage: "laptopcomputer")
            }
            Text("3. When it asks, enter the key in its secure prompt.")
        } header: {
            Text("Let your assistant set it up")
        } footer: {
            Text("Paste your key only into your assistant's secure credential prompt, never into a chat.")
        }
    }

    @ViewBuilder
    private func issuedSection(_ issued: AgentConnectionIssuedResponse) -> some View {
        Section {
            Text("Copy this key now. LuminaVault will not show it again.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(issued.token)
                .font(.system(size: 13, design: .monospaced))
                .textSelection(.enabled)
            Text(issued.setup.config)
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
            if let safe = issued.setup.safe {
                Text(safe)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
            }
            if let export = issued.setup.export {
                Text(export)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
            }
            Button(copied ? "Copied" : "Copy setup prompt") {
                UIPasteboard.general.string = issued.setup.prompt
                copied = true
            }
            Button("Done") {
                viewModel.dismissIssued()
                copied = false
            }
        } header: {
            Text("Your key — shown once")
        }
    }
}
