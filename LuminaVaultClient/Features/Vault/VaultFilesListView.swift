// LuminaVaultClient/LuminaVaultClient/Features/Vault/VaultFilesListView.swift
// HER-105: middle pane of the three-pane vault browser (Spaces → Files →
// Reader). Renders the files inside a Space with pull-to-refresh, an
// empty-state nudge, and a long-press context menu (move / delete /
// share).
import SwiftUI

struct VaultFilesListView: View {

    @Environment(\.lvPalette) private var palette

    let space: SpaceDTO
    @Bindable var vm: VaultFilesViewModel
    let vaultClient: VaultClientProtocol
    let memoryClient: MemoryClientProtocol
    let uploadClient: any VaultUploadClientProtocol

    /// Optional so previews and snapshots need no app shell.
    @Environment(AppState.self) private var appState: AppState?
    @State private var fileToDelete: VaultFileDTO?
    @State private var fileToRename: VaultFileDTO?
    @State private var renameInput: String = ""
    /// Backlog E8.5: saved views show only while properties are on.
    @State private var propertiesOn = false

    init(space: SpaceDTO, vaultClient: VaultClientProtocol, memoryClient: MemoryClientProtocol, uploadClient: any VaultUploadClientProtocol) {
        self.space = space
        self.vaultClient = vaultClient
        self.memoryClient = memoryClient
        self.uploadClient = uploadClient
        self._vm = Bindable(wrappedValue: VaultFilesViewModel(vaultClient: vaultClient, spaceSlug: space.slug))
    }

    var body: some View {
        content
            .navigationTitle(space.name)
            .navigationBarTitleDisplayMode(.inline)
            .lvBackground()
            // Runs on appear and again whenever the assistant moves or deletes a note.
            .task(id: appState?.vaultFilesRevision) { await vm.load() }
            .refreshable { await vm.load() }
            .task { propertiesOn = (try? await vaultClient.propertyTypes()) != nil }
            .toolbar {
                if propertiesOn {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink {
                            VaultViewsListView(vaultClient: vaultClient, memoryClient: memoryClient, uploadClient: uploadClient)
                        } label: {
                            Label("Views", systemImage: "tablecells")
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        VaultTrashView(vaultClient: vaultClient)
                    } label: {
                        Label("Trash", systemImage: "trash")
                    }
                }
            }
            .noteShortcuts(vaultClient: vaultClient, memoryClient: memoryClient, uploadClient: uploadClient)
            .alert("Move to Trash?",
                   isPresented: Binding(
                       get: { fileToDelete != nil },
                       set: { if !$0 { fileToDelete = nil } }
                   ),
                   presenting: fileToDelete) { file in
                Button("Move to Trash", role: .destructive) {
                    Task { await vm.delete(file: file) }
                    fileToDelete = nil
                }
                Button("Cancel", role: .cancel) { fileToDelete = nil }
            } message: { file in
                Text("You can restore \(file.path) from Trash for \(VaultTrashItem.retentionDays) days.")
            }
            .alert("Move file",
                   isPresented: Binding(
                       get: { fileToRename != nil },
                       set: { if !$0 { fileToRename = nil } }
                   ),
                   presenting: fileToRename) { file in
                TextField("New path", text: $renameInput)
                Button("Move") {
                    // Per segment: the server refuses a space at either end
                    // of one, so `notes / My Note.md` would be a 400.
                    let target = VaultName.trimSegments(renameInput)
                    if !target.isEmpty {
                        Task { await vm.move(file: file, newPath: target) }
                    }
                    fileToRename = nil
                }
                Button("Cancel", role: .cancel) { fileToRename = nil }
            } message: { file in
                Text("Current path: \(file.path)")
            }
    }

    @ViewBuilder
    private var content: some View {
        if vm.isLoading && vm.files.isEmpty {
            ProgressView().controlSize(.large)
        } else if vm.files.isEmpty {
            emptyState
        } else {
            list
        }
    }

    private var list: some View {
        List {
            Picker("Filter", selection: $vm.filter) {
                ForEach(VaultFilesViewModel.NoteFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))

            ForEach(vm.displayedFiles) { file in
                NavigationLink {
                    MarkdownReaderView(file: file, vaultClient: vaultClient, memoryClient: memoryClient, uploadClient: uploadClient)
                } label: {
                    fileRow(file)
                }
                .contextMenu {
                    Button {
                        renameInput = file.path
                        fileToRename = file
                    } label: { Label("Move…", systemImage: "arrow.up.right.square") }
                    ShareLink(item: file.path) {
                        Label("Share path", systemImage: "square.and.arrow.up")
                    }
                    Button(role: .destructive) {
                        fileToDelete = file
                    } label: { Label("Delete", systemImage: "trash") }
                }
                .listRowBackground(Color.clear)
            }

            if vm.displayedFiles.isEmpty {
                Text(emptyFilterMessage)
                    .lvFont(.footnote)
                    .foregroundStyle(palette.textSecondary)
                    .listRowBackground(Color.clear)
            }

            // Pagination sentinel. This used to hang off the last row's
            // `.onAppear` compared against `vm.files.last` — which is the last
            // *fetched* file, not the last *displayed* one, so under the Notes
            // or Todos filter the trigger row was usually never rendered and
            // pagination stopped silently. A footer row also keeps paging when
            // the current filter matches nothing on the pages fetched so far.
            if vm.nextCursor != nil {
                HStack { Spacer(); ProgressView(); Spacer() }
                    .listRowBackground(Color.clear)
                    .onAppear { Task { await vm.loadMore() } }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private var emptyFilterMessage: String {
        switch vm.filter {
        case .all: return "No files in this space."
        case .notes: return "No notes in this space."
        case .todos: return "No todos in this space."
        }
    }

    private func fileRow(_ file: VaultFileDTO) -> some View {
        VaultFileRow(file: file)
    }

    private var emptyState: some View {
        LVEmptyState(
            mascot: .idle,
            headline: "No files in this space yet.",
            supporting: "Capture your first memory or note from the Home tab.",
            backgroundImage: "LogoMark"
        )
    }
}
