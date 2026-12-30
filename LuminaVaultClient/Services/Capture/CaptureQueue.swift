// LuminaVaultClient/LuminaVaultClient/Services/Capture/CaptureQueue.swift
//
// HER-34 — actor wrapping the `PendingCapture` ModelContainer. Public
// API is enqueue / pending / delete / markFailure. The actor instantiates
// a fresh `ModelContext` per call (ModelContext is non-Sendable; storing
// one across `await` would crash under strict concurrency).

import Foundation
import SwiftData

protocol CaptureQueueProtocol: Sendable {
    func enqueue(_ snapshot: CaptureSnapshot) async throws
    /// This account's rows still awaiting a drain. Like `failed()` and
    /// `count()`, throws while nobody is signed in. Deliberately excludes `.failed`, so a
    /// caller watching this alone cannot tell a drained row from a dead one —
    /// see `failed()`.
    func pending() async throws -> [CaptureRowSnapshot]
    /// Rows that exhausted `CaptureDrainer.maxAttempts` and stopped retrying.
    /// They stay in the store; nothing deletes them but the user.
    func failed() async throws -> [CaptureRowSnapshot]
    /// Put a failed row back in the queue with its attempt count cleared.
    func retry(id: UUID) async throws
    func delete(id: UUID) async throws
    func markFailure(id: UUID, error: String, flipToFailed: Bool) async throws
    func count() async throws -> Int
    /// Every row of this account, waiting or failed. For sign-out and account
    /// deletion.
    func deleteAll() async throws
    /// Whether the account `row` belongs to is still the one signed in. Asked
    /// before each request, because the session can end while a drain runs.
    func canSend(_ row: CaptureRowSnapshot) async -> Bool
}

extension CaptureQueueProtocol {
    // Defaults so the existing test fakes keep compiling; the real queue
    // overrides them.
    func failed() async throws -> [CaptureRowSnapshot] { [] }
    func retry(id _: UUID) async throws {}
    func deleteAll() async throws {}
    func canSend(_: CaptureRowSnapshot) async -> Bool { true }
}

/// Inbound enqueue payload. Reference-types like SwiftData `@Model`
/// instances can't cross actor boundaries, so the public API takes
/// value-typed snapshots.
nonisolated struct CaptureSnapshot: Sendable {
    let id: UUID
    let createdAt: Date
    let captionText: String?
    let imageData: Data
    let contentType: String
    let fileExtension: String
    let lat: Double?
    let lng: Double?
    let accuracyM: Double?
    let placeName: String?
    let spaceID: UUID?
    let kind: PendingCaptureKind
    /// HER-257 — populated only when `kind == .url`.
    let urlString: String?
    /// Set only when the capture was made earlier, by the share extension.
    /// Otherwise the queue fills in whoever is signed in.
    var accountID: UUID?

    init(
        id: UUID = UUID(),
        createdAt: Date = .now,
        captionText: String? = nil,
        imageData: Data,
        contentType: String,
        fileExtension: String,
        lat: Double? = nil,
        lng: Double? = nil,
        accuracyM: Double? = nil,
        placeName: String? = nil,
        spaceID: UUID? = nil,
        kind: PendingCaptureKind = .photo,
        urlString: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.captionText = captionText
        self.imageData = imageData
        self.contentType = contentType
        self.fileExtension = fileExtension
        self.lat = lat
        self.lng = lng
        self.accuracyM = accuracyM
        self.placeName = placeName
        self.spaceID = spaceID
        self.kind = kind
        self.urlString = urlString
    }

    /// HER-256 — convenience for text-only memory captures. Leaves the
    /// photo-specific fields empty; the drainer routes `.text` rows
    /// straight to `MemoryHTTPClient.upsert` and skips the vault upload.
    static func text(
        id: UUID = UUID(),
        body: String,
        createdAt: Date = .now,
        lat: Double? = nil,
        lng: Double? = nil,
        accuracyM: Double? = nil,
        placeName: String? = nil,
        spaceID: UUID? = nil
    ) -> CaptureSnapshot {
        CaptureSnapshot(
            id: id,
            createdAt: createdAt,
            captionText: body,
            imageData: Data(),
            contentType: "",
            fileExtension: "",
            lat: lat,
            lng: lng,
            accuracyM: accuracyM,
            placeName: placeName,
            spaceID: spaceID,
            kind: .text,
        )
    }

    /// Share-extension text capture that must preserve Space association.
    /// The drainer uploads the body as markdown to the vault, then upserts
    /// memory content for search continuity.
    static func textFile(
        id: UUID = UUID(),
        body: String,
        note: String? = nil,
        spaceID: UUID? = nil,
        createdAt: Date = .now
    ) -> CaptureSnapshot {
        let rendered = Self.renderSharedText(body: body, note: note)
        return CaptureSnapshot(
            id: id,
            createdAt: createdAt,
            captionText: body,
            imageData: Data(rendered.utf8),
            contentType: "text/markdown",
            fileExtension: "md",
            spaceID: spaceID,
            kind: .textFile,
        )
    }

    /// A recorded voice note. The audio rides in `imageData`; the drainer
    /// transcribes it and stores the transcript, then the audio is discarded
    /// with the queue row.
    static func voice(
        id: UUID = UUID(),
        audio: Data,
        contentType: String = "audio/mp4",
        fileExtension: String = "m4a",
        spaceID: UUID? = nil,
        createdAt: Date = .now
    ) -> CaptureSnapshot {
        CaptureSnapshot(
            id: id,
            createdAt: createdAt,
            captionText: nil,
            imageData: audio,
            contentType: contentType,
            fileExtension: fileExtension,
            spaceID: spaceID,
            kind: .voice,
        )
    }

    /// HER-257 — convenience for URL/link captures. Drainer posts these
    /// to `POST /v1/capture/safari` (HER-149) which enriches asynchronously
    /// (OG / oEmbed / X scrape) and persists a vault file.
    static func url(
        id: UUID = UUID(),
        url: String,
        note: String? = nil,
        spaceID: UUID? = nil,
        createdAt: Date = .now
    ) -> CaptureSnapshot {
        CaptureSnapshot(
            id: id,
            createdAt: createdAt,
            captionText: note?.isEmpty == true ? nil : note,
            imageData: Data(),
            contentType: "",
            fileExtension: "",
            spaceID: spaceID,
            kind: .url,
            urlString: url,
        )
    }

    static func renderSharedText(body: String, note: String?) -> String {
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmedNote, !trimmedNote.isEmpty else { return trimmedBody + "\n" }
        return "\(trimmedNote)\n\n---\n\n\(trimmedBody)\n"
    }
}

/// Outbound row snapshot — what the drainer iterates. Avoids handing
/// out the live `@Model` reference.
nonisolated struct CaptureRowSnapshot: Sendable, Identifiable {
    let id: UUID
    let createdAt: Date
    let captionText: String?
    let imageData: Data
    let contentType: String
    let fileExtension: String
    let lat: Double?
    let lng: Double?
    let accuracyM: Double?
    let placeName: String?
    let spaceID: UUID?
    let kind: PendingCaptureKind
    let urlString: String?
    let attempts: Int
    /// Why the last attempt failed. Defaulted so existing constructions keep
    /// compiling; only `failed()` has a reason worth showing.
    var lastError: String? = nil
    var accountID: UUID? = nil
}

actor CaptureQueue: CaptureQueueProtocol {
    private let container: ModelContainer
    private let account: CaptureAccount

    init(container: ModelContainer, account: CaptureAccount) {
        self.container = container
        self.account = account
    }

    /// Convenience initializer used by the production app — creates an
    /// on-disk SwiftData store for `PendingCapture` rows. Tests use the
    /// in-memory `ModelConfiguration` overload below.
    ///
    /// A file of its own, not the default one `SwiftDataStack` uses: opening
    /// a store removes the tables of models it was not opened with, so two
    /// containers on one file delete each other's rows.
    static func makeProductionContainer() throws -> ModelContainer {
        try ModelContainer(for: PendingCapture.self, configurations: ModelConfiguration("Captures"))
    }

    static func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(for: PendingCapture.self, configurations: config)
    }

    func enqueue(_ snapshot: CaptureSnapshot) async throws {
        guard let accountID = snapshot.accountID ?? account.owner else { throw CaptureAccount.SignedOut() }
        let ctx = ModelContext(container)
        let row = PendingCapture(
            id: snapshot.id,
            createdAt: snapshot.createdAt,
            captionText: snapshot.captionText,
            imageData: snapshot.imageData,
            contentType: snapshot.contentType,
            fileExtension: snapshot.fileExtension,
            lat: snapshot.lat,
            lng: snapshot.lng,
            accuracyM: snapshot.accuracyM,
            placeName: snapshot.placeName,
            spaceID: snapshot.spaceID,
            accountID: accountID,
            kind: snapshot.kind,
            urlString: snapshot.urlString,
        )
        ctx.insert(row)
        try ctx.save()
    }

    func pending() async throws -> [CaptureRowSnapshot] {
        try rows(in: .pending)
    }

    private func rows(in state: PendingCaptureState) throws -> [CaptureRowSnapshot] {
        // Not an empty list: a caller takes a row that is gone for one that
        // was sent.
        guard let current = account.current() else { throw CaptureAccount.SignedOut() }
        let owner: UUID? = current
        let stateRaw = state.rawValue
        let descriptor = FetchDescriptor<PendingCapture>(
            predicate: #Predicate { $0.stateRaw == stateRaw && $0.accountID == owner },
            sortBy: [SortDescriptor(\.createdAt)],
        )
        return try ModelContext(container).fetch(descriptor).map(Self.snapshot(of:))
    }

    func canSend(_ row: CaptureRowSnapshot) async -> Bool {
        row.accountID != nil && row.accountID == account.current()
    }

    /// Captures from before they had an account go to whoever was already
    /// signed in when the app was updated. A sign-in is remembered before
    /// this runs, so an account that signs in later never gets them. Returns
    /// the account that did.
    func claimUnowned() async throws -> UUID? {
        guard account.last() == nil, let accountID = account.current() else { return nil }
        let ctx = ModelContext(container)
        for row in try ctx.fetch(FetchDescriptor<PendingCapture>(predicate: #Predicate { $0.accountID == nil })) {
            row.accountID = accountID
        }
        try ctx.save()
        return accountID
    }

    /// `@Model` instances cannot cross an actor boundary, so every query hands
    /// back value-typed snapshots. Shared by `pending()` and `failed()`.
    nonisolated private static func snapshot(of row: PendingCapture) -> CaptureRowSnapshot {
        CaptureRowSnapshot(
            id: row.id,
            createdAt: row.createdAt,
            captionText: row.captionText,
            imageData: row.imageData,
            contentType: row.contentType,
            fileExtension: row.fileExtension,
            lat: row.lat,
            lng: row.lng,
            accuracyM: row.accuracyM,
            placeName: row.placeName,
            spaceID: row.spaceID,
            kind: row.kind,
            urlString: row.urlString,
            attempts: row.attempts,
            lastError: row.lastError,
            accountID: row.accountID,
        )
    }

    func delete(id: UUID) async throws {
        let ctx = ModelContext(container)
        let descriptor = FetchDescriptor<PendingCapture>(
            predicate: #Predicate { $0.id == id },
        )
        if let row = try ctx.fetch(descriptor).first {
            ctx.delete(row)
            try ctx.save()
        }
    }

    func failed() async throws -> [CaptureRowSnapshot] {
        try rows(in: .failed)
    }

    func retry(id: UUID) async throws {
        let ctx = ModelContext(container)
        let descriptor = FetchDescriptor<PendingCapture>(
            predicate: #Predicate { $0.id == id },
        )
        guard let row = try ctx.fetch(descriptor).first else { return }
        // Attempts reset too: a retry the user asked for should get the full
        // run of tries, not the one left over from the last failure.
        row.attempts = 0
        row.lastError = nil
        row.stateRaw = PendingCaptureState.pending.rawValue
        try ctx.save()
    }

    func markFailure(id: UUID, error: String, flipToFailed: Bool) async throws {
        let ctx = ModelContext(container)
        let descriptor = FetchDescriptor<PendingCapture>(
            predicate: #Predicate { $0.id == id },
        )
        guard let row = try ctx.fetch(descriptor).first else { return }
        row.attempts += 1
        row.lastError = error
        if flipToFailed {
            row.stateRaw = PendingCaptureState.failed.rawValue
        }
        try ctx.save()
    }

    func count() async throws -> Int {
        guard let current = account.current() else { throw CaptureAccount.SignedOut() }
        let owner: UUID? = current
        return try ModelContext(container)
            .fetchCount(FetchDescriptor<PendingCapture>(predicate: #Predicate { $0.accountID == owner }))
    }

    func deleteAll() async throws {
        let ctx = ModelContext(container)
        // Rows nobody owns go too: no account could ever send or see them.
        let owner = account.owner
        let descriptor = FetchDescriptor<PendingCapture>(
            predicate: #Predicate { $0.accountID == owner || $0.accountID == nil },
        )
        for row in try ctx.fetch(descriptor) {
            ctx.delete(row)
        }
        try ctx.save()
    }
}
