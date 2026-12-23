// LuminaVaultClient/LuminaVaultClient/Features/Workspaces/WorkspacesView.swift
//
// HER-249 — Workspaces evolves Spaces into the OS-level context container
// (sessions / tasks / skills / files bound to a single workspace). v1
// ships the nav re-skin only; the actual binding lives in follow-up
// tickets. This view wraps SpacesListView and exposes a workspace-aware
// header so downstream surfaces can filter by active workspace later.

import LuminaVaultShared
import SwiftUI

struct WorkspacesView: View {
    @State private var teamViewModel: TeamSpacesViewModel
    /// Kept here, as the parent builds a new one each time it redraws. Passed
    /// through, that one replaced the loaded list with an empty one.
    @State private var vm: SpacesViewModel
    let vaultClient: any VaultClientProtocol
    let memoryClient: any MemoryQueryClientProtocol
    let memoryDetailClient: any MemoryClientProtocol
    let uploadClient: any VaultUploadClientProtocol

    init(vm: SpacesViewModel, vaultClient: any VaultClientProtocol,
         memoryClient: any MemoryQueryClientProtocol, memoryDetailClient: any MemoryClientProtocol,
         uploadClient: any VaultUploadClientProtocol, teamClient: TeamHTTPClient,
         activeVaultStore: ActiveVaultStore,
         currentUserIDProvider: @escaping @MainActor () -> UUID?)
    {
        _vm = State(initialValue: vm)
        self.vaultClient = vaultClient
        self.memoryClient = memoryClient
        self.memoryDetailClient = memoryDetailClient
        self.uploadClient = uploadClient
        _teamViewModel = State(initialValue: TeamSpacesViewModel(
            client: teamClient,
            store: activeVaultStore,
            userIDProvider: currentUserIDProvider
        ))
    }

    var body: some View {
        SpacesListView(
            vm: vm,
            vaultClient: vaultClient,
            memoryClient: memoryClient,
            memoryDetailClient: memoryDetailClient,
            uploadClient: uploadClient
        )
        // The switcher is chrome, not content: pinned above the list as a
        // bar so the search field the list owns stays directly under the
        // navigation title.
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                TeamVaultSwitcher(viewModel: teamViewModel) {
                    await vm.vaultChanged()
                }
                .padding(.vertical, 4)
                Divider()
            }
            // By default a background also fills the safe area above it, which
            // here is the navigation bar: it painted over the large title.
            .background(.bar, ignoresSafeAreaEdges: .horizontal)
        }
        .task { await teamViewModel.load() }
        .navigationTitle("Spaces")
    }
}
