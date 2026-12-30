// LuminaVaultClient/LuminaVaultClientTests/CaptureAccountTests.swift
//
// A capture belongs to the account it was made for. Only that account's session
// sends or shows it.
import LuminaVaultShared
import SwiftData
import XCTest
@testable import LuminaVaultClient

/// Who is signed in, as `CaptureAccount` sees it.
final nonisolated class SessionStub: @unchecked Sendable {
    private let lock = NSLock()
    private var current: UUID?
    private var last: UUID?

    init(_ current: UUID?, last: UUID? = nil) {
        self.current = current
        self.last = last ?? current
    }

    /// The first launch after the update: signed in, nothing remembered yet.
    static func updated(signedInAs id: UUID) -> SessionStub {
        let stub = SessionStub(id)
        stub.last = nil
        return stub
    }

    func signIn(_ id: UUID) {
        lock.withLock { current = id; last = id }
    }

    func expire() {
        lock.withLock { current = nil }
    }

    var account: CaptureAccount {
        CaptureAccount(
            current: { self.lock.withLock { self.current } },
            last: { self.lock.withLock { self.last } },
            remember: { id in self.lock.withLock { self.last = id } },
        )
    }
}

private final nonisolated class SessionToken: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?
    var value: String? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@MainActor
final class CaptureAccountTests: XCTestCase {
    private let anna = UUID()
    private let ben = UUID()

    private func makeQueue(_ session: SessionStub) throws -> CaptureQueue {
        try CaptureQueue(container: CaptureQueue.makeInMemoryContainer(), account: session.account)
    }

    // MARK: - Two accounts

    func testAnotherAccountNeitherSeesNorCountsWaitingCaptures() async throws {
        let session = SessionStub(anna)
        let queue = try makeQueue(session)
        try await queue.enqueue(.text(body: "waiting"))
        try await queue.enqueue(.text(body: "failed"))
        let failing = try await queue.pending()[1].id
        try await queue.markFailure(id: failing, error: "offline", flipToFailed: true)

        session.expire()
        // An empty list would read as "sent" on Home.
        await assertSignedOut { _ = try await queue.pending() }
        await assertSignedOut { _ = try await queue.failed() }
        await assertSignedOut { _ = try await queue.count() }
        session.signIn(ben)
        try await assertVisible(queue, pending: [], failed: [])
        session.signIn(anna)
        try await assertVisible(queue, pending: ["waiting"], failed: ["failed"])
    }

    func testSigningOutLeavesTheOtherAccountsCaptures() async throws {
        let session = SessionStub(anna)
        let queue = try makeQueue(session)
        try await queue.enqueue(.text(body: "anna"))
        session.signIn(ben)
        try await queue.enqueue(.text(body: "ben"))

        try await queue.deleteAll()

        try await assertVisible(queue, pending: [], failed: [])
        session.signIn(anna)
        try await assertVisible(queue, pending: ["anna"], failed: [])
    }

    func testACaptureAfterTheSessionExpiredBelongsToTheLastAccount() async throws {
        let session = SessionStub(anna)
        let queue = try makeQueue(session)
        session.expire()
        try await queue.enqueue(.text(body: "from Siri"))

        session.signIn(ben)
        try await assertVisible(queue, pending: [], failed: [])
        session.signIn(anna)
        try await assertVisible(queue, pending: ["from Siri"], failed: [])
    }

    func testNothingIsStoredForNobody() async throws {
        let queue = try makeQueue(SessionStub(nil))
        await assertSignedOut { try await queue.enqueue(.text(body: "whose?")) }
    }

    // MARK: - Sending

    func testOnlyTheSignedInAccountsCapturesAreSent() async throws {
        let session = SessionStub(anna)
        let queue = try makeQueue(session)
        let vault = UploadSpy()
        let drainer = CaptureDrainer(queue: queue, vaultUploader: vault, memoryClient: MockMemoryClient())
        try await queue.enqueue(.text(body: "anna"))
        session.expire()
        session.signIn(ben)
        try await queue.enqueue(.text(body: "ben"))

        await drainer.tick()
        XCTAssertEqual(vault.sent, ["ben"])

        session.signIn(anna)
        await drainer.tick()
        XCTAssertEqual(vault.sent, ["ben", "anna"])
    }

    func testAnAccountChangeDuringADrainStopsTheRest() async throws {
        let session = SessionStub(anna)
        let queue = try makeQueue(session)
        let ben = ben
        let vault = UploadSpy { session.signIn(ben) }
        let drainer = CaptureDrainer(queue: queue, vaultUploader: vault, memoryClient: MockMemoryClient())
        try await queue.enqueue(.text(body: "first", createdAt: Date(timeIntervalSince1970: 1)))
        try await queue.enqueue(.text(body: "second", createdAt: Date(timeIntervalSince1970: 2)))

        await drainer.tick()

        XCTAssertEqual(vault.sent, ["first"])
        session.signIn(anna)
        let left = try await queue.pending()
        XCTAssertEqual(left.map(\.captionText), ["second"])
        XCTAssertEqual(left.map(\.attempts), [0], "waiting is not a failed attempt")
    }

    // MARK: - Captures from before the update

    func testAStoreFromTheVersionBeforeOpensAndGoesToTheSignedInAccount() async throws {
        let url = try writeStoreFromTheVersionBefore()
        let session = SessionStub.updated(signedInAs: anna)
        let queue = try CaptureQueue(container: open(url), account: session.account)

        let owner = try await queue.claimUnowned()

        XCTAssertEqual(owner, anna)
        try await assertVisible(queue, pending: ["older"], failed: [])
        let row = try await queue.pending()[0]
        XCTAssertEqual(row.kind, .text)
        XCTAssertEqual(row.attempts, 2)
    }

    func testAnAccountThatSignsInLaterDoesNotGetOlderCaptures() async throws {
        let url = try writeStoreFromTheVersionBefore()
        let session = SessionStub(nil)
        let queue = try CaptureQueue(container: open(url), account: session.account)
        session.signIn(ben)

        let owner = try await queue.claimUnowned()

        XCTAssertNil(owner)
        try await assertVisible(queue, pending: [], failed: [])
    }

    private func open(_ url: URL) throws -> ModelContainer {
        try ModelContainer(for: PendingCapture.self, configurations: ModelConfiguration(url: url))
    }

    private func writeStoreFromTheVersionBefore() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("captures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("default.store")
        let container = try ModelContainer(
            for: VersionBefore.PendingCapture.self, configurations: ModelConfiguration(url: url),
        )
        let context = ModelContext(container)
        context.insert(VersionBefore.PendingCapture(captionText: "older"))
        try context.save()
        return url
    }

    // MARK: - The account in a session token

    /// The shape the server signs (`Keyset.MintSession`).
    private func token(for id: UUID) -> String {
        func part(_ json: String) -> String {
            Data(json.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let header = part(#"{"alg":"HS256","kid":"lv-default","typ":"JWT"}"#)
        let payload = part(
            #"{"sub":"\#(id.uuidString)","exp":1798600000.123456,"iat":1798596400.123456,"jti":"\#(UUID().uuidString)"}"#,
        )
        return "\(header).\(payload).c2lnbmF0dXJl"
    }

    func testReadsTheAccountFromASessionToken() {
        XCTAssertEqual(CaptureAccount.accountID(inToken: token(for: anna)), anna)
        for unreadable in ["", "stub", "a.b.c", "a.e30.c"] {
            XCTAssertNil(CaptureAccount.accountID(inToken: unreadable), unreadable)
        }
    }

    func testTheSessionTokenDecidesWhoIsSignedIn() {
        let session = SessionToken()
        let account = CaptureAccount.live(token: { session.value })
        let before = account.last()
        defer { account.remember(before) }

        account.remember(ben)
        XCTAssertNil(account.current())
        XCTAssertEqual(account.owner, ben)
        session.value = token(for: anna)
        XCTAssertEqual(account.current(), anna)
        session.value = "a token of another kind"
        XCTAssertEqual(account.current(), ben)
        account.remember(nil)
        session.value = nil
        XCTAssertNil(account.owner)
    }

    private func assertSignedOut(line: UInt = #line, _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("expected it to be refused", line: line)
        } catch {
            XCTAssertTrue(error is CaptureAccount.SignedOut, "\(error)", line: line)
        }
    }

    private func assertVisible(
        _ queue: CaptureQueue, pending: [String], failed: [String], line: UInt = #line,
    ) async throws {
        let waiting = try await queue.pending()
        let stopped = try await queue.failed()
        let count = try await queue.count()
        XCTAssertEqual(waiting.map(\.captionText), pending, line: line)
        XCTAssertEqual(stopped.map(\.captionText), failed, line: line)
        XCTAssertEqual(count, pending.count + failed.count, line: line)
    }
}

/// Records the text of each note it is asked to store.
@MainActor
private final class UploadSpy: VaultUploadClientProtocol {
    private(set) var sent: [String] = []
    private let onUpload: () -> Void

    init(onUpload: @escaping () -> Void = {}) {
        self.onUpload = onUpload
    }

    func uploadAsset(
        data: Data, contentType: String, relativePath: String, spaceID _: UUID?,
    ) async throws -> VaultUploadResponse {
        sent.append(String(bytes: data, encoding: .utf8) ?? "")
        onUpload()
        return VaultUploadResponse(path: relativePath, size: data.count, contentType: contentType, sha256: "")
    }
}

/// `PendingCapture` as it was before it had an account.
private enum VersionBefore {
    @Model
    final class PendingCapture {
        @Attribute(.unique) var id: UUID = UUID()
        var createdAt: Date = Date.now
        var captionText: String?
        var imageData: Data = Data()
        var contentType: String = ""
        var fileExtension: String = ""
        var kindRaw: String = "text"
        var urlString: String?
        var lat: Double?
        var lng: Double?
        var accuracyM: Double?
        var placeName: String?
        var spaceID: UUID?
        var attempts: Int = 2
        var lastError: String?
        var stateRaw: String = "pending"

        init(captionText: String) {
            self.captionText = captionText
        }
    }
}
