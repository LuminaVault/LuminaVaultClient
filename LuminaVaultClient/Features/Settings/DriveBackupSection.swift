// LuminaVaultClient/LuminaVaultClient/Features/Settings/DriveBackupSection.swift
//
// "Back up to Google Drive" in Settings → Privacy & Data: a `Section` for that
// screen's `List`. The screen loads the view model and speaks its notices, so
// scrolling this section away and back does neither again.

import LuminaVaultShared
import SwiftUI

struct DriveBackupSection: View {
    let viewModel: DriveBackupViewModel
    @State private var showDisconnectConfirm = false

    var body: some View {
        if viewModel.isVisible {
            Section {
                if let status = viewModel.status {
                    statusRows(status)
                }
                outcomeRows
                if let status = viewModel.status {
                    if viewModel.isLinked {
                        scheduleRows(status)
                    }
                    actionRows(status)
                }
            } header: {
                Text(DriveBackupViewModel.title)
            } footer: {
                VStack(alignment: .leading, spacing: LVSpacing.sm) {
                    if viewModel.isLinked {
                        Text(DriveBackupViewModel.disconnectNote)
                    }
                    Text(DriveBackupViewModel.summary)
                }
            }
        }
    }

    @ViewBuilder
    private func statusRows(_ status: DriveBackupStatusDTO) -> some View {
        if status.connected {
            // Finishing a connect has no button of its own any more.
            progressRow(viewModel.working == .connect && viewModel.connectLabel == nil) {
                Label(
                    status.accountEmail.map { "Connected as \($0)" } ?? "Connected",
                    systemImage: "person.crop.circle",
                )
            }
        }
        if let problem = viewModel.problem {
            Label(problem, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.red)
        } else if let line = viewModel.pendingLine {
            Text(line)
                .font(.footnote)
        }
        if let line = viewModel.lastBackupLine {
            Text(line)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func scheduleRows(_ status: DriveBackupStatusDTO) -> some View {
        Toggle(isOn: Binding(
            get: { status.enabled },
            set: { enabled in Task { await viewModel.setEnabled(enabled) } },
        )) {
            progressRow(viewModel.working == .schedule) { Text("Back up on a schedule") }
        }
        .disabled(viewModel.isWorking)
        Picker(selection: Binding(
            get: { status.intervalDays },
            set: { days in Task { await viewModel.setInterval(days) } },
        )) {
            ForEach(DriveBackupViewModel.intervals, id: \.days) { interval in
                Text(interval.label).tag(interval.days)
            }
        } label: {
            progressRow(viewModel.working == .interval) { Text("How often") }
        }
        .disabled(viewModel.isWorking)
    }

    @ViewBuilder
    private var outcomeRows: some View {
        if let notice = viewModel.notice {
            Text(notice)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        if let error = viewModel.error {
            Text(error)
                .font(.footnote)
                .foregroundStyle(.red)
            if viewModel.canRetry {
                Button { Task { await viewModel.load() } } label: {
                    progressRow(viewModel.isLoading) { Text("Retry") }
                }
                .disabled(viewModel.isWorking || viewModel.isLoading)
            }
        }
    }

    @ViewBuilder
    private func actionRows(_ status: DriveBackupStatusDTO) -> some View {
        if let label = viewModel.connectLabel {
            Button { Task { await viewModel.connect() } } label: {
                progressRow(viewModel.working == .connect) { Text(label) }
            }
            .disabled(viewModel.isWorking)
        }
        if status.connected {
            Button { Task { await viewModel.runNow() } } label: {
                progressRow(viewModel.working == .run) { Text("Back up now") }
            }
            .disabled(viewModel.isWorking)
        }
        if viewModel.isLinked {
            Button(role: .destructive) { showDisconnectConfirm = true } label: {
                progressRow(viewModel.working == .disconnect) { Text("Disconnect") }
            }
            .disabled(viewModel.isWorking)
            .accessibilityHint(DriveBackupViewModel.disconnectNote)
            .confirmationDialog(
                "Disconnect Google Drive?",
                isPresented: $showDisconnectConfirm,
                titleVisibility: .visible,
            ) {
                Button("Disconnect", role: .destructive) { Task { await viewModel.disconnect() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(DriveBackupViewModel.disconnectNote)
            }
        }
    }

    /// A spinner at the end of the row, as "Export my data" has.
    @ViewBuilder
    private func progressRow(_ inProgress: Bool, @ViewBuilder _ label: () -> some View) -> some View {
        if inProgress {
            HStack {
                label()
                Spacer()
                ProgressView()
            }
        } else {
            label()
        }
    }
}
