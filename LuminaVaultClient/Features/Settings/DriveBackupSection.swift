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
            Label(
                status.accountEmail.map { "Connected as \($0)" } ?? "Connected",
                systemImage: "person.crop.circle",
            )
        }
        if let problem = viewModel.problem {
            Label(problem, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.red)
        } else if viewModel.isRunPending {
            Text(DriveBackupViewModel.pendingLine)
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
        Toggle("Back up on a schedule", isOn: Binding(
            get: { status.enabled },
            set: { enabled in Task { await viewModel.setEnabled(enabled) } },
        ))
        .disabled(viewModel.isWorking)
        Picker("How often", selection: Binding(
            get: { status.intervalDays },
            set: { days in Task { await viewModel.setInterval(days) } },
        )) {
            ForEach(DriveBackupViewModel.intervals, id: \.days) { interval in
                Text(interval.label).tag(interval.days)
            }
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
                Button("Retry") { Task { await viewModel.load() } }
                    .disabled(viewModel.isWorking)
            }
        }
    }

    @ViewBuilder
    private func actionRows(_ status: DriveBackupStatusDTO) -> some View {
        if let label = viewModel.connectLabel {
            Button(label) { Task { await viewModel.connect() } }
                .disabled(viewModel.isWorking)
        }
        if status.connected {
            Button("Back up now") { Task { await viewModel.runNow() } }
                .disabled(viewModel.isWorking)
        }
        if viewModel.isLinked {
            Button("Disconnect", role: .destructive) { showDisconnectConfirm = true }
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
}
