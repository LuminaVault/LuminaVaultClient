// LuminaVaultClient/LuminaVaultClient/App/CaptureCoordinator.swift
//
// HER-34 — owns the lifetime of the SwiftData `ModelContainer`, the
// `CaptureQueue` actor, and the `CaptureDrainer` actor. Wired by
// `LuminaVaultClientApp` after authentication + vault initialization.
// Style mirrors `HealthKitCoordinator` (HER-202) — one instance per
// app session, started after login, stopped on sign-out.

import Foundation
import OSLog
import SwiftData
import SwiftUI

nonisolated private let log = Logger(subsystem: "com.luminavault", category: "capture.coordinator")

@MainActor
final class CaptureCoordinator {
    private(set) var queue: CaptureQueue?
    private(set) var drainer: CaptureDrainer?
    /// HER-CaptureTab — exposed so the capture surfaces can hand the Spaces
    /// client to the picker VM without giving it AppState access.
    private(set) var spacesClient: (any SpacesClientProtocol)?
    private(set) var ingestionClient: (any IngestionClientProtocol)?
    private(set) var hermesCapabilitiesClient: (any HermesCapabilitiesClientProtocol)?
    private(set) var vaultUploader: (any VaultUploadClientProtocol)?
    private var container: ModelContainer?
    /// Outlives any one drainer, so a screen that subscribed before sign-in
    /// finished (or across a sign-out/sign-in) keeps hearing outcomes.
    let outcomes = CaptureOutcomeBroadcaster()

    private let tokenProvider: @Sendable () async -> String?
    private let providedHTTPClient: BaseHTTPClient?
    private let account: CaptureAccount

    init(
        account: CaptureAccount,
        tokenProvider: @escaping @Sendable () async -> String?,
        httpClient: BaseHTTPClient? = nil
    ) {
        self.account = account
        self.tokenProvider = tokenProvider
        providedHTTPClient = httpClient
    }

    func start() async {
        guard queue == nil else { return }
        do {
            let container = try CaptureQueue.makeProductionContainer()
            self.container = container
            let queue = CaptureQueue(container: container, account: account)
            self.queue = queue

            let httpBase = providedHTTPClient ?? BaseHTTPClient(tokenProvider: tokenProvider)
            let uploader = VaultUploadHTTPClient(client: httpBase)
            vaultUploader = uploader
            let memory = MemoryHTTPClient(client: httpBase)
            let safari = CaptureSafariHTTPClient(client: httpBase)
            let transcribe = TranscribeHTTPClient(client: httpBase)
            spacesClient = SpacesHTTPClient(client: httpBase)
            BackgroundIngestionUploader.shared.configure(
                tokenProvider: tokenProvider,
                refreshAuthorization: {
                    _ = try? await httpBase.execute(IngestionEndpoints.List())
                }
            )
            ingestionClient = IngestionHTTPClient(client: httpBase, backgroundUploader: .shared)
            hermesCapabilitiesClient = HermesCapabilitiesHTTPClient(client: httpBase)
            let drainer = CaptureDrainer(
                queue: queue,
                vaultUploader: uploader,
                memoryClient: memory,
                safariClient: safari,
                transcribeClient: transcribe,
                outcomes: outcomes
            )
            self.drainer = drainer
            await claimOlderCaptures()
            await drainer.start()

            // HER-258 — replay any shares queued by `LuminaVaultShareExtension`
            // while the app was backgrounded. Each row becomes a durable
            // capture in the live queue; the drainer picks them up on the
            // next tick (already kicked above via `drainer.start()`).
            await drainShareExtensionQueue()

            log.info("capture coordinator started")
        } catch {
            log.error("capture coordinator start failed: \(error.localizedDescription)")
        }
    }

    /// HER-258 — drain the App Group `pendingShares.json` that the
    /// Share Extension wrote while the host app was suspended or
    /// terminated. Best-effort: per-row failures are logged but never
    /// block startup, since a broken row in the App Group must never
    /// hard-fail the capture coordinator.
    func drainShareExtensionQueue() async {
        guard let queue else { return }
        await claimOlderCaptures()
        let current = account.current()
        let pending = SharedShareQueue.loadAll().filter { $0.accountID != nil && $0.accountID == current }
        guard !pending.isEmpty else { return }
        log.info("draining \(pending.count) share-extension capture(s)")
        for share in pending {
            do {
                var snapshot = try Self.captureSnapshot(from: share)
                snapshot.accountID = share.accountID
                try await queue.enqueue(snapshot)
                try SharedShareQueue.remove(id: share.id)
            } catch {
                log.error("enqueue failed for share id=\(share.id.uuidString): \(error.localizedDescription)")
            }
        }
        await drainer?.tick()
    }

    /// Once, after the update that gave captures an account.
    private func claimOlderCaptures() async {
        do {
            guard let owner = try await queue?.claimUnowned() else { return }
            try SharedShareQueue.claimUnowned(for: owner)
            account.remember(owner)
        } catch {
            log.error("claiming older captures failed: \(error.localizedDescription)")
        }
    }

    private static func captureSnapshot(from share: PendingShare) throws -> CaptureSnapshot {
        switch share.kind {
        case .url:
            guard let url = share.url?.nilIfEmpty else { throw ShareDrainError.missingPayload }
            return CaptureSnapshot.url(
                id: share.id,
                url: url,
                note: share.note,
                spaceID: share.spaceID,
                createdAt: share.capturedAt
            )
        case .text:
            guard let text = share.text?.nilIfEmpty else { throw ShareDrainError.missingPayload }
            return CaptureSnapshot.textFile(
                id: share.id,
                body: text,
                note: share.note,
                spaceID: share.spaceID,
                createdAt: share.capturedAt
            )
        case .image:
            guard let data = try SharedShareQueue.assetData(for: share),
                  let contentType = share.contentType?.nilIfEmpty,
                  let fileExtension = share.fileExtension?.nilIfEmpty
            else {
                throw ShareDrainError.missingPayload
            }
            return CaptureSnapshot(
                id: share.id,
                createdAt: share.capturedAt,
                captionText: share.note?.nilIfEmpty,
                imageData: data,
                contentType: contentType,
                fileExtension: fileExtension,
                spaceID: share.spaceID,
                kind: .photo
            )
        }
    }

    func stop() async {
        await drainer?.stop()
        drainer = nil
        queue = nil
        spacesClient = nil
        ingestionClient = nil
        container = nil
        log.info("capture coordinator stopped")
    }

    /// Bridge used by `CapturePhotosViewModel` to kick a drain after a
    /// save. Held weak via the `Sendable` closure indirection so the VM
    /// doesn't extend the coordinator's lifetime.
    var drainerHandle: CaptureDrainerHandle {
        CaptureDrainerHandle(
            kick: { [weak drainer] in
                await drainer?.tick()
            },
            outcomes: { [outcomes] in outcomes.subscribe() }
        )
    }
}

private enum ShareDrainError: Error {
    case missingPayload
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

// MARK: - Environment

private struct CaptureCoordinatorKey: EnvironmentKey {
    static let defaultValue: CaptureCoordinator? = nil
}

extension EnvironmentValues {
    /// The live coordinator, or nil until `appState.vaultInitialized`. Capture
    /// controls disable themselves while it is nil rather than accepting a
    /// capture they cannot store.
    var captureCoordinator: CaptureCoordinator? {
        get { self[CaptureCoordinatorKey.self] }
        set { self[CaptureCoordinatorKey.self] = newValue }
    }
}
