import Foundation
import LuminaVaultShared
import XCTest
@testable import LuminaVaultClient

/// A vault and another site that only remember what they were asked.
@MainActor
private final class StubSources {
    var files: [String: Data] = [:]
    var listed: [VaultFileDTO] = []
    /// Errors to throw for a path, one per read, before its file is served.
    var failures: [String: [any Error]] = [:]
    private(set) var reads: [String] = []
    private(set) var queries: [String] = []
    private(set) var remoteRequests: [URL] = []
    private(set) var sleeps: [TimeInterval] = []
    var sleepError: (any Error)?

    func fetcher() -> NoteImageFetcher {
        NoteImageFetcher(
            read: { path in
                self.reads.append(path)
                if var queue = self.failures[path], !queue.isEmpty {
                    let error = queue.removeFirst()
                    self.failures[path] = queue
                    throw error
                }
                guard let data = self.files[path] else { throw APIError.httpError(statusCode: 404, data: Data()) }
                return data
            },
            list: { query in
                self.queries.append(query)
                return self.listed
            },
            remote: { url in
                self.remoteRequests.append(url)
                return Data("remote".utf8)
            },
            sleep: { seconds in
                self.sleeps.append(seconds)
                if let error = self.sleepError {
                    throw error
                }
            },
        )
    }
}

@MainActor
final class NoteImageFetcherTests: XCTestCase {
    private let space = UUID()
    private var note: NotePlace {
        NotePlace(path: "trips/japan/day1.md", spaceID: space)
    }

    private let bytes = Data("png".utf8)

    private func link(_ target: String) -> NoteImageReference {
        NoteImageReference(target: target, embed: false)
    }

    private func embed(_ target: String) -> NoteImageReference {
        NoteImageReference(target: target, embed: true)
    }

    private func file(_ path: String, space: UUID? = nil) -> VaultFileDTO {
        VaultFileDTO(id: UUID(), path: path, contentType: "image/png", sizeBytes: 3, sha256: "", spaceId: space)
    }

    // MARK: - Where a vault image is found

    func testRelativePathIsReadFromTheNotesFolder() async throws {
        let sources = StubSources()
        sources.files["trips/japan/img/a.png"] = bytes
        let data = try await sources.fetcher().vaultImage(link("img/a.png"), note: note)
        XCTAssertEqual(data, bytes)
        XCTAssertEqual(sources.reads, ["trips/japan/img/a.png"])
        XCTAssertEqual(sources.queries, [])
    }

    func testParentFolderIsWorkedOutBeforeTheRequest() async throws {
        let sources = StubSources()
        sources.files["trips/shared/a.png"] = bytes
        let data = try await sources.fetcher().vaultImage(link("../shared/a.png"), note: note)
        XCTAssertEqual(data, bytes)
        XCTAssertEqual(sources.reads, ["trips/shared/a.png"])
    }

    func testPathFromTheRootIsTriedAfterTheNotesFolder() async throws {
        let sources = StubSources()
        sources.files["assets/a.png"] = bytes
        let data = try await sources.fetcher().vaultImage(link("assets/a.png"), note: note)
        XCTAssertEqual(data, bytes)
        XCTAssertEqual(sources.reads, ["trips/japan/assets/a.png", "assets/a.png"])
    }

    func testLeadingSlashMeansTheRootOnly() async throws {
        let sources = StubSources()
        sources.files["assets/a.png"] = bytes
        let data = try await sources.fetcher().vaultImage(link("/assets/a.png"), note: note)
        XCTAssertEqual(data, bytes)
        XCTAssertEqual(sources.reads, ["assets/a.png"])
    }

    func testPercentEncodedNameFromANoteIsAskedForDecoded() async throws {
        let sources = StubSources()
        sources.files["trips/japan/My Photo 1.png"] = bytes
        let written = NoteImageLink.classify(src: "My%20Photo%201.png", alt: "")
        guard case let .vault(reference) = written.source else { return XCTFail("not a vault image") }
        let data = try await sources.fetcher().vaultImage(reference, note: note)
        XCTAssertEqual(data, bytes)
        XCTAssertEqual(sources.reads, ["trips/japan/My Photo 1.png"])
    }

    func testEmbedIsFoundByName() async throws {
        let sources = StubSources()
        sources.listed = [file("zoo/my-photo.png"), file("zoo/photo.png")]
        sources.files["zoo/photo.png"] = bytes
        let data = try await sources.fetcher().vaultImage(embed("photo.png"), note: note)
        XCTAssertEqual(data, bytes)
        XCTAssertEqual(sources.queries, ["/photo.png"])
        XCTAssertEqual(sources.reads, ["zoo/photo.png"])
    }

    func testAmbiguousNameGoesToTheNotesFolderThenItsSpace() async throws {
        let sources = StubSources()
        sources.listed = [
            file("zoo/photo.png", space: UUID()),
            file("trips/photo.png", space: space),
            file("trips/japan/photo.png", space: space),
        ]
        for listed in sources.listed {
            sources.files[listed.path] = Data(listed.path.utf8)
        }

        let fetcher = sources.fetcher()
        let inFolder = try await fetcher.vaultImage(embed("photo.png"), note: note)
        XCTAssertEqual(inFolder, Data("trips/japan/photo.png".utf8))

        sources.listed.removeLast()
        let inSpace = try await fetcher.vaultImage(embed("photo.png"), note: note)
        XCTAssertEqual(inSpace, Data("trips/photo.png".utf8))

        sources.listed.removeLast()
        let anywhere = try await fetcher.vaultImage(embed("PHOTO.png"), note: note)
        XCTAssertEqual(anywhere, Data("zoo/photo.png".utf8))
    }

    func testImageAtTheVaultRootIsFoundByName() async throws {
        // The search asks for "/photo.png", which a root path never contains.
        let sources = StubSources()
        sources.files["photo.png"] = bytes
        let data = try await sources.fetcher().vaultImage(embed("photo.png"), note: note)
        XCTAssertEqual(data, bytes)
        XCTAssertEqual(sources.reads, ["photo.png"])
    }

    func testLinkThatMatchesNoPathFallsBackToTheName() async throws {
        let sources = StubSources()
        sources.listed = [file("attachments/a.png")]
        sources.files["attachments/a.png"] = bytes
        let data = try await sources.fetcher().vaultImage(link("img/a.png"), note: note)
        XCTAssertEqual(data, bytes)
        XCTAssertEqual(sources.reads, ["trips/japan/img/a.png", "img/a.png", "attachments/a.png"])
    }

    func testMissingImageIsNilAndNotAnError() async throws {
        let sources = StubSources()
        let data = try await sources.fetcher().vaultImage(link("img/a.png"), note: note)
        XCTAssertNil(data)
        XCTAssertEqual(sources.reads, ["trips/japan/img/a.png", "img/a.png", "a.png"])
    }

    func testAPathAlreadyTriedIsNotAskedForTwice() async throws {
        let sources = StubSources()
        sources.listed = [file("trips/japan/a.png")]
        let data = try await sources.fetcher().vaultImage(link("a.png"), note: note)
        XCTAssertNil(data)
        XCTAssertEqual(sources.reads, ["trips/japan/a.png", "a.png"])
    }

    func testAFileThatIsNotAnImageIsNeverAskedFor() async throws {
        let sources = StubSources()
        sources.files["trips/japan/secret.md"] = bytes
        sources.files["trips/japan/diagram.svg"] = bytes
        let fetcher = sources.fetcher()
        let note = try await fetcher.vaultImage(link("secret.md"), note: note)
        let svg = try await fetcher.vaultImage(link("diagram.svg"), note: self.note)
        XCTAssertNil(note)
        XCTAssertNil(svg)
        XCTAssertEqual(sources.reads, [])
        XCTAssertEqual(sources.queries, [])
    }

    func testOtherErrorsAreNotMistakenForMissing() async {
        let sources = StubSources()
        sources.failures["trips/japan/a.png"] = [APIError.httpError(statusCode: 500, data: Data())]
        do {
            _ = try await sources.fetcher().vaultImage(link("a.png"), note: note)
            XCTFail("expected the server error")
        } catch {
            guard case APIError.httpError(statusCode: 500, data: _) = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(sources.reads, ["trips/japan/a.png"])
    }

    // MARK: - A busy server

    func testWaitsAsLongAsTheServerAsksThenTriesAgain() async throws {
        let sources = StubSources()
        sources.files["trips/japan/a.png"] = bytes
        sources.failures["trips/japan/a.png"] = [APIError.rateLimited(retryAfter: 7)]
        let data = try await sources.fetcher().vaultImage(link("a.png"), note: note)
        XCTAssertEqual(data, bytes)
        XCTAssertEqual(sources.sleeps, [7])
        XCTAssertEqual(sources.reads, ["trips/japan/a.png", "trips/japan/a.png"])
    }

    func testWaitIsKeptBetweenOneSecondAndAMinute() async throws {
        let sources = StubSources()
        sources.files["trips/japan/a.png"] = bytes
        sources.failures["trips/japan/a.png"] = [
            APIError.rateLimited(retryAfter: 0),
            APIError.rateLimited(retryAfter: 600),
            APIError.rateLimited(retryAfter: nil),
        ]
        _ = try await sources.fetcher().vaultImage(link("a.png"), note: note)
        XCTAssertEqual(sources.sleeps, [1, 60, 20])
    }

    func testAPlain429CountsAsBusyToo() async throws {
        let sources = StubSources()
        sources.files["trips/japan/a.png"] = bytes
        sources.failures["trips/japan/a.png"] = [APIError.httpError(statusCode: 429, data: Data())]
        let data = try await sources.fetcher().vaultImage(link("a.png"), note: note)
        XCTAssertEqual(data, bytes)
        XCTAssertEqual(sources.sleeps, [20])
    }

    func testAPlain429WithTheServersEnvelopeIsWaitedFor() async throws {
        let sources = StubSources()
        sources.files["trips/japan/a.png"] = bytes
        let body = Data(#"{"error":{"message":"rate limit exceeded"}}"#.utf8)
        sources.failures["trips/japan/a.png"] = [APIError.httpError(statusCode: 429, data: body)]
        let data = try await sources.fetcher().vaultImage(link("a.png"), note: note)
        XCTAssertEqual(data, bytes)
        XCTAssertEqual(sources.sleeps, [20])
    }

    /// A 429 that names a code is an allowance used up. Waiting a minute for
    /// it only keeps the reader looking at a spinner.
    func testAUsedUpAllowanceIsNotWaitedFor() async {
        let sources = StubSources()
        sources.files["trips/japan/a.png"] = bytes
        let body = Data(#"{"error":{"code":"quota_exceeded","message":"Out of storage","retry_after_seconds":3600}}"#
            .utf8)
        sources.failures["trips/japan/a.png"] = [APIError.httpError(statusCode: 429, data: body)]
        do {
            _ = try await sources.fetcher().vaultImage(link("a.png"), note: note)
            XCTFail("expected the error")
        } catch {
            guard case APIError.httpError(statusCode: 429, data: _) = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(sources.sleeps, [])
        XCTAssertEqual(sources.reads, ["trips/japan/a.png"])
    }

    func testGivesUpAfterThreeWaits() async {
        let sources = StubSources()
        sources.failures["trips/japan/a.png"] = Array(repeating: APIError.rateLimited(retryAfter: 1), count: 10)
        do {
            _ = try await sources.fetcher().vaultImage(link("a.png"), note: note)
            XCTFail("expected the rate limit")
        } catch {
            guard case APIError.rateLimited = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(sources.sleeps.count, NoteImageFetcher.maxWaits)
        XCTAssertEqual(sources.reads.count, NoteImageFetcher.maxWaits + 1)
    }

    func testTheSearchWaitsToo() async throws {
        let sources = StubSources()
        sources.files["photo.png"] = bytes
        sources.failures["photo.png"] = [APIError.rateLimited(retryAfter: 3)]
        let data = try await sources.fetcher().vaultImage(embed("photo.png"), note: note)
        XCTAssertEqual(data, bytes)
        XCTAssertEqual(sources.sleeps, [3])
    }

    // MARK: - Cancellation

    func testCancelledWaitAsksForNothingMore() async {
        let sources = StubSources()
        sources.files["trips/japan/a.png"] = bytes
        sources.failures["trips/japan/a.png"] = [APIError.rateLimited(retryAfter: 5)]
        sources.sleepError = CancellationError()
        do {
            _ = try await sources.fetcher().vaultImage(link("a.png"), note: note)
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(sources.reads, ["trips/japan/a.png"])
    }

    func testCancelledTaskStopsBeforeTheWait() async {
        let sources = StubSources()
        sources.files["trips/japan/a.png"] = bytes
        sources.failures["trips/japan/a.png"] = [APIError.rateLimited(retryAfter: 5)]
        let fetcher = sources.fetcher()
        let note = note
        let reference = link("a.png")
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await fetcher.vaultImage(reference, note: note)
        }
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(sources.sleeps, [])
        XCTAssertEqual(sources.reads, ["trips/japan/a.png"])
    }

    // MARK: - Images on other sites

    private func defaults() -> UserDefaults {
        let name = "NoteImageFetcherTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testRemoteImageIsRefusedBeforeConsentAndNoRequestIsMade() async {
        let sources = StubSources()
        let gate = RemoteImageGate(defaults: defaults())
        do {
            _ = try await sources.fetcher().remoteImage("https://example.com/a.png?note=secret", gate: gate)
            XCTFail("expected the image to be held")
        } catch {
            XCTAssertEqual(error as? NoteImageError, .held)
        }
        XCTAssertEqual(sources.remoteRequests, [])
    }

    func testShowImagesCoversTheAddressesAskedForAndNoOther() async throws {
        let sources = StubSources()
        let gate = RemoteImageGate(defaults: defaults())
        let fetcher = sources.fetcher()
        gate.show(["https://example.com/a.png"])

        let data = try await fetcher.remoteImage("https://example.com/a.png", gate: gate)
        XCTAssertEqual(data, Data("remote".utf8))
        do {
            _ = try await fetcher.remoteImage("https://example.com/new.png?leak=1", gate: gate)
            XCTFail("an address added later must be asked about again")
        } catch {
            XCTAssertEqual(error as? NoteImageError, .held)
        }
        XCTAssertEqual(sources.remoteRequests.map(\.absoluteString), ["https://example.com/a.png"])
    }

    func testOnlyHTTPSIsEverRequested() async {
        let sources = StubSources()
        let gate = RemoteImageGate(defaults: defaults())
        gate.setAlways(true)
        for address in ["http://example.com/a.png", "file:///etc/passwd", "not a url"] {
            do {
                _ = try await sources.fetcher().remoteImage(address, gate: gate)
                XCTFail("\(address) must not load")
            } catch {
                XCTAssertEqual(error as? NoteImageError, .held)
            }
        }
        XCTAssertEqual(sources.remoteRequests, [])
    }

    func testAlwaysShowIsRememberedAndHideTakesEverythingBack() {
        let store = defaults()
        let gate = RemoteImageGate(defaults: store)
        XCTAssertFalse(gate.always)
        XCTAssertEqual(gate.held(among: ["https://a.example/1.png"]), ["https://a.example/1.png"])

        gate.setAlways(true)
        XCTAssertTrue(gate.allows("https://anything.example/x.png"))
        XCTAssertTrue(RemoteImageGate(defaults: store).always)

        gate.show(["https://a.example/1.png"])
        gate.setAlways(false)
        XCTAssertFalse(gate.allows("https://a.example/1.png"))
        XCTAssertFalse(RemoteImageGate(defaults: store).always)
    }

    func testEveryChangeMovesTheRevision() {
        let gate = RemoteImageGate(defaults: defaults())
        let start = gate.revision
        gate.show(["https://a.example/1.png"])
        XCTAssertEqual(gate.revision, start + 1)
        gate.setAlways(true)
        gate.setAlways(false)
        XCTAssertEqual(gate.revision, start + 3)
    }

    /// "Always show" is one setting: turned off in a note opened on top, it
    /// is off in the note underneath, without that one being opened again.
    func testAlwaysShowTurnedOffInOneReaderHoldsTheOthers() {
        let preference = RemoteImagePreference(defaults: defaults())
        let under = RemoteImageGate(preference: preference)
        let onTop = RemoteImageGate(preference: preference)
        let address = "https://a.example/1.png"

        onTop.setAlways(true)
        XCTAssertTrue(under.allows(address))

        let before = under.revision
        onTop.setAlways(false)
        XCTAssertFalse(under.always)
        XCTAssertFalse(under.allows(address))
        XCTAssertNotEqual(under.revision, before)
    }

    func testShowImagesStaysWithItsOwnReader() {
        let preference = RemoteImagePreference(defaults: defaults())
        let one = RemoteImageGate(preference: preference)
        let other = RemoteImageGate(preference: preference)
        one.show(["https://a.example/1.png"])
        XCTAssertTrue(one.allows("https://a.example/1.png"))
        XCTAssertFalse(other.allows("https://a.example/1.png"))
    }
}

// MARK: - The other site

/// Answers as the address asks: `type` is the Content-Type, `size` the bytes
/// sent, `length` the Content-Length (left out when absent), `status` the code.
private final class StubSite: URLProtocol {
    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        func value(_ name: String) -> String? {
            parts.queryItems?.first { $0.name == name }?.value
        }
        var headers: [String: String] = [:]
        headers["Content-Type"] = value("type")
        headers["Content-Length"] = value("length")
        let status = value("status").flatMap { Int($0) } ?? 200
        guard let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: headers,
        )
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        var left = value("size").flatMap { Int($0) } ?? 0
        while left > 0 {
            let chunk = min(left, 1024)
            client?.urlProtocol(self, didLoad: Data(repeating: 7, count: chunk))
            left -= chunk
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class RemoteImageFetchTests: XCTestCase {
    private func session() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubSite.self]
        return URLSession(configuration: configuration)
    }

    private func fetch(_ query: String, maxBytes: Int = 4096) async throws -> Data {
        let url = try XCTUnwrap(URL(string: "https://site.example/picture?" + query))
        return try await RemoteImageFetch.data(from: url, session: session(), maxBytes: maxBytes)
    }

    private func assertRefused(_ query: String, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await fetch(query)
            XCTFail("expected a refusal", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? NoteImageError, .badResponse, file: file, line: line)
        }
    }

    func testAnImageWithinTheLimitIsReturnedWhole() async throws {
        let data = try await fetch("type=image/png&size=3000&length=3000")
        XCTAssertEqual(data.count, 3000)
        let unsized = try await fetch("type=image/jpeg&size=4096")
        XCTAssertEqual(unsized.count, 4096)
    }

    func testAResponseThatIsNotAnImageIsRefused() async {
        await assertRefused("type=text/html&size=100&length=100")
        await assertRefused("type=application/json&size=10")
    }

    func testAFileStoreThatNamesNoImageTypeIsNotRefused() async throws {
        let bytes = try await fetch("type=application/octet-stream&size=100&length=100")
        XCTAssertEqual(bytes.count, 100)
        let untyped = try await fetch("size=100")
        XCTAssertEqual(untyped.count, 100)
    }

    func testAnImageThatSaysItIsTooLargeIsRefused() async {
        await assertRefused("type=image/png&size=10&length=5000")
    }

    func testAnImageThatGrowsPastTheLimitIsRefused() async {
        // No length given, so only the count as it arrives can tell.
        await assertRefused("type=image/png&size=5000")
    }

    func testAnErrorStatusIsRefused() async {
        await assertRefused("type=image/png&size=10&length=10&status=404")
    }

    func testOnlyHTTPSIsAskedFor() async throws {
        let url = try XCTUnwrap(URL(string: "http://site.example/picture?type=image/png&size=10"))
        do {
            _ = try await RemoteImageFetch.data(from: url, session: session(), maxBytes: 4096)
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? NoteImageError, .badResponse)
        }
    }

    func testContentTypesThatAreImages() {
        XCTAssertTrue(RemoteImageFetch.mayBeImage("image/png"))
        XCTAssertTrue(RemoteImageFetch.mayBeImage(" Image/JPEG; q=1"))
        XCTAssertTrue(RemoteImageFetch.mayBeImage("Binary/Octet-Stream"))
        XCTAssertTrue(RemoteImageFetch.mayBeImage("application/octet-stream; charset=binary"))
        XCTAssertTrue(RemoteImageFetch.mayBeImage(nil))
        XCTAssertFalse(RemoteImageFetch.mayBeImage("text/html; charset=utf-8"))
        XCTAssertFalse(RemoteImageFetch.mayBeImage("application/json"))
    }
}
