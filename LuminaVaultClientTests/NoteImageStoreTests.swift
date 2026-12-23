import Foundation
import ImageIO
import LuminaVaultShared
import UIKit
import XCTest
@testable import LuminaVaultClient

/// What the reader ends up showing for an image, against a vault and another
/// site that only remember what they were asked.
@MainActor
final class NoteImageStoreTests: XCTestCase {
    private var files: [String: Data] = [:]
    private var failures: [String: [any Error]] = [:]
    private var reads: [String] = []
    private var remoteRequests: [URL] = []
    private var remoteData = Data()
    private var decodes = 0
    private var active = 0
    private var mostActive = 0
    private let note = NotePlace(path: "trips/day1.md", spaceID: nil)

    private func gate() -> RemoteImageGate {
        let name = "NoteImageStoreTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return RemoteImageGate(defaults: defaults)
    }

    private func store(gate: RemoteImageGate, sleep: @escaping NoteImageFetcher.Sleep = { _ in }) -> NoteImageStore {
        let fetcher = NoteImageFetcher(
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
            list: { _ in [] },
            remote: { url in
                self.remoteRequests.append(url)
                return self.remoteData
            },
            sleep: sleep,
        )
        return NoteImageStore(note: note, gate: gate, fetcher: fetcher) { data, maxPixel in
            self.decodes += 1
            return NoteImageDecoder.downsample(data, maxPixel: maxPixel)
        }
    }

    private func png(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: width, height: height)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func link(_ markdownSource: String, alt: String = "") -> NoteImageLink {
        NoteImageLink.classify(src: markdownSource, alt: alt)
    }

    private func problem(_ result: NoteImageResult, file: StaticString = #filePath, line: UInt = #line) -> String? {
        if case let .problem(message) = result {
            return message
        }
        XCTFail("expected words in place of the image", file: file, line: line)
        return nil
    }

    // MARK: - Vault images

    func testVaultImageIsDecodedNoLargerThanAsked() async throws {
        files["trips/a.png"] = png(width: 800, height: 400)
        let result = try await store(gate: gate()).result(for: link("a.png"), maxPixel: 200)
        guard case let .image(image) = result else { return XCTFail("expected a picture") }
        XCTAssertEqual(image.size.width, 200, accuracy: 1)
        XCTAssertEqual(image.size.height, 100, accuracy: 1)
    }

    func testSmallImageIsNotBlownUp() async throws {
        files["trips/a.png"] = png(width: 40, height: 20)
        let result = try await store(gate: gate()).result(for: link("a.png"), maxPixel: 1600)
        guard case let .image(image) = result else { return XCTFail("expected a picture") }
        XCTAssertEqual(image.size, CGSize(width: 40, height: 20))
    }

    func testLoadedImageIsNotFetchedAgain() async throws {
        files["trips/a.png"] = png(width: 40, height: 20)
        let store = store(gate: gate())
        _ = try await store.result(for: link("a.png"))
        _ = try await store.result(for: link("a.png", alt: "the same file|30"))
        XCTAssertEqual(reads, ["trips/a.png"])
        XCTAssertEqual(decodes, 1)
    }

    func testMissingImageIsNamed() async throws {
        let result = try await store(gate: gate()).result(for: link("img/photo.png"))
        XCTAssertEqual(problem(result), "Image not found: photo.png")
    }

    func testMissingEmbedIsNamed() async throws {
        let result = try await store(gate: gate()).result(for: .embed(target: "Pasted image 1.png", label: "300"))
        XCTAssertEqual(problem(result), "Image not found: Pasted image 1.png")
    }

    func testUnsupportedTypeIsNamedAndNeverAskedFor() async throws {
        files["trips/diagram.svg"] = Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8)
        let result = try await store(gate: gate()).result(for: link("diagram.svg"))
        XCTAssertEqual(problem(result), "Unsupported image: diagram.svg")
        XCTAssertEqual(reads, [])
    }

    func testBytesThatAreNotAnImageAreNamed() async throws {
        files["trips/a.png"] = Data("not a png".utf8)
        let result = try await store(gate: gate()).result(for: link("a.png"))
        XCTAssertEqual(problem(result), "This device cannot show a.png")
    }

    func testServerErrorIsNamed() async throws {
        failures["trips/a.png"] = [APIError.httpError(statusCode: 500, data: Data())]
        let result = try await store(gate: gate()).result(for: link("a.png"))
        XCTAssertEqual(problem(result), "Could not load a.png")
    }

    func testBusyServerIsWaitedForAndTheImageShown() async throws {
        files["trips/a.png"] = png(width: 40, height: 20)
        failures["trips/a.png"] = [APIError.rateLimited(retryAfter: 9)]
        var sleeps: [TimeInterval] = []
        let result = try await store(gate: gate(), sleep: { sleeps.append($0) }).result(for: link("a.png"))
        guard case .image = result else { return XCTFail("expected a picture") }
        XCTAssertEqual(sleeps, [9])
        XCTAssertEqual(reads, ["trips/a.png", "trips/a.png"])
    }

    func testCancelledLoadIsNotAFailureAndLeavesNothingBehind() async throws {
        files["trips/a.png"] = png(width: 40, height: 20)
        failures["trips/a.png"] = [APIError.rateLimited(retryAfter: 9)]
        let cancelled = store(gate: gate(), sleep: { _ in throw CancellationError() })
        do {
            _ = try await cancelled.result(for: link("a.png"))
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        XCTAssertEqual(reads, ["trips/a.png"])
        XCTAssertEqual(decodes, 0)

        // The next look at it loads it: nothing was remembered as failed.
        let result = try await cancelled.result(for: link("a.png"))
        guard case .image = result else { return XCTFail("expected a picture") }
    }

    func testCancelledRequestIsNotAFailure() async {
        failures["trips/a.png"] = [APIError.networkFailure(URLError(.cancelled))]
        do {
            _ = try await store(gate: gate()).result(for: link("a.png"))
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    // MARK: - Images on other sites

    func testRemoteImageIsHeldAndNothingIsRequested() async throws {
        let store = store(gate: gate())
        let named = try await store.result(for: link("https://example.com/a.png?note=secret", alt: "A chart"))
        let unnamed = try await store.result(for: link("http://example.com/b.png"))
        XCTAssertEqual(problem(named), "A chart")
        XCTAssertEqual(problem(unnamed), "Image from example.com")
        XCTAssertEqual(remoteRequests, [])
        XCTAssertEqual(reads, [])
    }

    func testRemoteImageLoadsOnceAskedFor() async throws {
        remoteData = png(width: 40, height: 20)
        let gate = gate()
        let store = store(gate: gate)
        gate.show(["https://example.com/a.png"])
        let result = try await store.result(for: link("https://example.com/a.png"))
        guard case .image = result else { return XCTFail("expected a picture") }
        XCTAssertEqual(remoteRequests.map(\.absoluteString), ["https://example.com/a.png"])
        // Never through the vault client, which sends the user's token.
        XCTAssertEqual(reads, [])
    }

    func testHidingImagesHoldsALoadedOneAgain() async throws {
        remoteData = png(width: 40, height: 20)
        let gate = gate()
        let store = store(gate: gate)
        gate.setAlways(true)
        _ = try await store.result(for: link("https://example.com/a.png"))
        gate.setAlways(false)
        let result = try await store.result(for: link("https://example.com/a.png"))
        XCTAssertEqual(problem(result), "Image from example.com")
        XCTAssertEqual(remoteRequests.count, 1)
    }

    func testAURLTheMarkdownWasNotRewrittenForIsStillHeld() async throws {
        // A reference-style image reaches the provider as its bare address.
        let store = store(gate: gate())
        let raw = NoteImageLink(providerURL: URL(string: "https://example.com/a.png?leak=1"), label: "x")
        let handWritten = NoteImageLink(
            providerURL: URL(string: "luminavault-image://remote?src=https://example.com/b.png"),
            label: "",
        )
        _ = try await store.result(for: raw)
        _ = try await store.result(for: handWritten)
        XCTAssertEqual(remoteRequests, [])
    }

    func testRemoteFailureNamesTheSite() async throws {
        remoteData = Data("<html>".utf8)
        let gate = gate()
        gate.setAlways(true)
        let result = try await store(gate: gate).result(for: link("https://example.com/a.png"))
        XCTAssertEqual(problem(result), "Could not load the image from example.com")
    }

    // MARK: - Other kinds

    func testOtherSchemesShowTheirText() async throws {
        let store = store(gate: gate())
        let result = try await store.result(for: NoteImageLink(
            providerURL: URL(string: "file:///etc/passwd"),
            label: "x",
        ))
        XCTAssertEqual(problem(result), "x")
        XCTAssertEqual(reads, [])
        XCTAssertEqual(remoteRequests, [])
    }

    func testDataImageIsShownWithoutARequest() async throws {
        let address = "data:image/png;base64," + png(width: 10, height: 10).base64EncodedString()
        let result = try await store(gate: gate()).result(for: link(address))
        guard case .image = result else { return XCTFail("expected a picture") }
        XCTAssertEqual(reads, [])
        XCTAssertEqual(remoteRequests, [])
    }

    func testInlineImageIsNeverAThrowForAProblem() async throws {
        let store = store(gate: gate())
        // Missing, held and unreadable each come back as a picture of words.
        for address in ["missing.png", "https://example.com/a.png", "file:///etc/passwd"] {
            let url = try XCTUnwrap(URL(string: address))
            _ = try await store.inlineImage(url: url, label: "x")
        }
        XCTAssertEqual(remoteRequests, [])
    }

    // MARK: - Many images, and images that lie about their size

    func testOnlyAFewImagesLoadAtOnce() async throws {
        let picture = png(width: 8, height: 8)
        let fetcher = NoteImageFetcher(
            read: { _ in
                self.active += 1
                self.mostActive = max(self.mostActive, self.active)
                for _ in 0 ..< 20 {
                    await Task.yield()
                }
                self.active -= 1
                return picture
            },
            list: { _ in [] },
        )
        let store = NoteImageStore(note: note, gate: gate(), fetcher: fetcher, loadsAtOnce: 2)
        let loads = (0 ..< 12).map { number in
            Task { @MainActor in try await store.result(for: self.link("p\(number).png")) }
        }
        for load in loads {
            guard case .image = try await load.value else { return XCTFail("expected a picture") }
        }
        XCTAssertEqual(mostActive, 2)
        XCTAssertEqual(active, 0)
    }

    func testACancelledLoadGivesItsTurnToTheNext() async throws {
        files["trips/b.png"] = png(width: 8, height: 8)
        let store = store(gate: gate(), sleep: { _ in try await Task.sleep(for: .seconds(60)) })
        // One turn at a time would be the hardest case; the store's own
        // limit is used, filled with loads that wait on a busy server.
        failures["trips/a.png"] = Array(repeating: APIError.rateLimited(retryAfter: 60), count: 50)
        let stuck = (0 ..< NoteImageStore.loadsAtOnce).map { _ in
            Task { @MainActor in try await store.result(for: self.link("a.png")) }
        }
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        let waiting = Task { @MainActor in try await store.result(for: self.link("b.png")) }
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        XCTAssertFalse(reads.contains("trips/b.png"))
        for task in stuck {
            task.cancel()
        }
        guard case .image = try await waiting.value else { return XCTFail("expected a picture") }
    }

    func testSlowSitesDoNotHoldUpTheVaultsImages() async throws {
        let picture = png(width: 8, height: 8)
        let fetcher = NoteImageFetcher(
            read: { _ in picture },
            list: { _ in [] },
            remote: { _ in
                self.active += 1
                try await Task.sleep(for: .seconds(60))
                self.active -= 1
                return picture
            },
        )
        let gate = gate()
        let addresses = (0 ..< 8).map { "https://slow.example/\($0).png" }
        gate.show(addresses)
        let store = NoteImageStore(note: note, gate: gate, fetcher: fetcher)
        let slow = addresses.map { address in
            Task { @MainActor in try await store.result(for: NoteImageLink(source: .remote(address), width: nil, alt: "")) }
        }
        for _ in 0 ..< 50 {
            await Task.yield()
        }
        XCTAssertEqual(active, NoteImageStore.remoteLoadsAtOnce)
        guard case .image = try await store.result(for: link("a.png")) else {
            return XCTFail("expected a picture")
        }
        // Not one of them has answered: the vault's image did not wait.
        XCTAssertEqual(active, NoteImageStore.remoteLoadsAtOnce)
        for task in slow {
            task.cancel()
        }
    }

    func testOnlyAJPEGMayHaveTheMostPixels() throws {
        let photo = try XCTUnwrap(UIImage(data: png(width: 8, height: 8))?.jpegData(compressionQuality: 1))
        let jpeg = try XCTUnwrap(CGImageSourceCreateWithData(photo as CFData, nil))
        let drawing = try XCTUnwrap(CGImageSourceCreateWithData(png(width: 8, height: 8) as CFData, nil))
        XCTAssertEqual(NoteImageDecoder.maxPixels(for: jpeg), NoteImageDecoder.maxJPEGPixels)
        XCTAssertEqual(NoteImageDecoder.maxPixels(for: drawing), NoteImageDecoder.maxSourcePixels)
    }

    func testSizesNoPictureHasAreRefused() {
        XCTAssertTrue(NoteImageDecoder.isDecodable(width: 8064, height: 6048))
        XCTAssertFalse(NoteImageDecoder.isDecodable(width: 16320, height: 12240))
        XCTAssertTrue(NoteImageDecoder.isDecodable(
            width: 16320, height: 12240, maxPixels: NoteImageDecoder.maxJPEGPixels,
        ))
        XCTAssertFalse(NoteImageDecoder.isDecodable(width: 30000, height: 30000))
        XCTAssertFalse(NoteImageDecoder.isDecodable(width: 70000, height: 10))
        XCTAssertFalse(NoteImageDecoder.isDecodable(width: 0, height: 10))
        XCTAssertFalse(NoteImageDecoder.isDecodable(width: 10, height: -1))
    }

    func testSizeIsReadFromTheFileWithoutDecodingIt() throws {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png(width: 30, height: 20) as CFData, nil))
        let size = try XCTUnwrap(NoteImageDecoder.pixelSize(of: source))
        XCTAssertEqual(size.width, 30)
        XCTAssertEqual(size.height, 20)
    }

    func testAPictureOverThePixelLimitIsNotDecoded() {
        // 30 by 20 is 600 pixels: over a limit of 100, well under the real one.
        let picture = png(width: 30, height: 20)
        XCTAssertNil(NoteImageDecoder.downsample(picture, maxPixel: 10, maxSourcePixels: 100))
        XCTAssertNotNil(NoteImageDecoder.downsample(picture, maxPixel: 10, maxSourcePixels: 600))
        XCTAssertNotNil(NoteImageDecoder.downsample(picture, maxPixel: 10))
    }

    func testAFileWhoseSizeCannotBeReadIsNotDecoded() async throws {
        // A real 4 by 4 picture whose header was changed to say 60,000 by
        // 60,000. ImageIO gives no size for it, and with no size there is
        // no decode.
        var forged = png(width: 4, height: 4)
        let side = withUnsafeBytes(of: UInt32(60000).bigEndian) { Array($0) }
        forged.replaceSubrange(16 ..< 20, with: side)
        forged.replaceSubrange(20 ..< 24, with: side)
        XCTAssertNil(NoteImageDecoder.downsample(forged, maxPixel: 100))

        files["trips/bomb.png"] = forged
        let result = try await store(gate: gate()).result(for: link("bomb.png"))
        guard case let .problem(message) = result else { return XCTFail("expected a problem") }
        XCTAssertEqual(message, "This device cannot show bomb.png")
    }

    func testTheRewriteIsKeptForTheSameText() {
        let store = store(gate: gate())
        let text = "![a](https://example.com/a.png)"
        XCTAssertEqual(store.rendered(text), NoteImageMarkdown.render(text))
        XCTAssertEqual(store.rendered(text), NoteImageMarkdown.render(text))
        XCTAssertEqual(store.rendered("plain").remoteAddresses, [])
        XCTAssertEqual(store.rendered(text).remoteAddresses, ["https://example.com/a.png"])
    }
}

/// The providers for text an AI wrote ask for nothing at all.
final class NoImageProviderTests: XCTestCase {
    func testInlineProviderRefusesEveryAddress() async throws {
        let url = try XCTUnwrap(URL(string: "https://example.com/a.png?note=secret"))
        do {
            _ = try await NoInlineImageProvider().image(with: url, label: "x")
            XCTFail("an image in a reply must not load")
        } catch {
            XCTAssertEqual(error as? NoteImageError, .held)
        }
    }
}
